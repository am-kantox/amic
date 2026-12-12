//! Personalised PageRank for Amic, as a Rust NIF.
//!
//! This implements the same algorithm as `AmicCore.Rank.Walk`, behind the same
//! `AmicCore.Rank.Engine` behaviour, so it can be swapped in by configuration
//! without touching the crawler, storage, or domain model.
//!
//! ## Why this exists
//!
//! Profiling showed the walk dominates ranking cost and scales with graph size:
//! a personalised walk spreads probability over every reachable node, so each
//! iteration is O(V + E) and the whole run is O(iterations × (V + E)). In Elixir
//! that is a lot of small map operations; in Rust it is a flat array sweep.
//!
//! ## Design
//!
//! The graph is flattened once per call into a compressed sparse row layout:
//!
//!   * `offsets[i]..offsets[i+1]` indexes into `targets` and `weights`
//!   * node ids are interned to `u32` indices up front
//!
//! The iteration then works on `Vec<f64>` with no hashing, which is the whole
//! point. Results are returned as `{actor_id, score}` pairs.
//!
//! ## Determinism
//!
//! Identical inputs produce identical output. Accumulation order is fixed by the
//! CSR layout, which is built from the input in a fixed order, so no sorting is
//! needed. This is the same guarantee `AmicCore.Rank.Walk` makes.

use rustler::{Encoder, Env, NifResult, Term};

mod atoms {
    rustler::atoms! {
        ok,
        error,
        unknown_seed,
        invalid_restart,
    }
}

/// One directed edge, as passed from Elixir.
///
/// Deliberately a plain tuple `{from_index, to_index, weight}` rather than a
/// struct: building 30k Elixir structs to hand to Rust cost 15x more than the
/// computation itself. Interned integer indices make the boundary cheap.
pub type NifEdge = (u32, u32, f64);

/// Rank options, as passed from Elixir.
#[derive(rustler::NifStruct)]
#[module = "AmicCore.Rank.Nif.Opts"]
pub struct NifOpts {
    pub limit: u32,
    pub restart: f64,
    pub iterations: u32,
    pub tolerance: f64,
    pub exclude: Vec<u32>,
    pub prune_ratio: f64,
}

/// Compressed sparse row adjacency.
struct Csr {
    offsets: Vec<usize>,
    targets: Vec<u32>,
    weights: Vec<f64>,
}

impl Csr {
    fn build(node_count: usize, edges: &[(u32, u32, f64)]) -> Self {
        let mut degrees = vec![0usize; node_count + 1];
        for &(from, _, _) in edges {
            degrees[from as usize + 1] += 1;
        }
        for i in 0..node_count {
            degrees[i + 1] += degrees[i];
        }

        let offsets = degrees.clone();
        let mut cursor = degrees;
        let mut targets = vec![0u32; edges.len()];
        let mut weights = vec![0.0f64; edges.len()];

        for &(from, to, weight) in edges {
            let slot = cursor[from as usize];
            targets[slot] = to;
            weights[slot] = weight;
            cursor[from as usize] += 1;
        }

        Csr {
            offsets,
            targets,
            weights,
        }
    }

    fn neighbours(&self, node: usize) -> std::ops::Range<usize> {
        self.offsets[node]..self.offsets[node + 1]
    }
}

fn rank_impl(
    node_count: usize,
    edges: &[(u32, u32, f64)],
    seed_index: usize,
    opts: &NifOpts,
) -> Vec<(u32, f64)> {
    let n = node_count;
    let csr = Csr::build(n, edges);

    // Personalised PageRank:
    //     r_next = (1 - d) * seed + d * (W * r_current)
    // with d = 1 - restart. Damping applies to the propagated mass, so mass
    // decays by d per hop and nearer nodes outrank distant ones.
    let damping = 1.0 - opts.restart;
    let mut current = vec![0.0f64; n];
    current[seed_index] = 1.0;

    let mut next = vec![0.0f64; n];

    for _ in 0..opts.iterations {
        for value in next.iter_mut() {
            *value = 0.0;
        }

        for node in 0..n {
            let mass = current[node];
            if mass <= 0.0 {
                continue;
            }

            let range = csr.neighbours(node);
            if range.is_empty() {
                continue;
            }

            let total: f64 = range.clone().map(|i| csr.weights[i]).sum();
            if total <= 0.0 {
                continue;
            }

            let share = damping * mass / total;
            for i in range {
                next[csr.targets[i] as usize] += share * csr.weights[i];
            }
        }

        // Restart term.
        next[seed_index] += opts.restart;

        // Relative mass pruning: a personalised walk spreads probability over
        // every reachable node, so cost scales with graph size rather than with
        // the neighbourhood that matters. The cutoff is relative to the largest
        // value, because total mass is normalised across the whole graph.
        if opts.prune_ratio > 0.0 {
            let max = next.iter().cloned().fold(0.0f64, f64::max);
            if max > 0.0 {
                let cutoff = max * opts.prune_ratio;
                for value in next.iter_mut() {
                    if *value < cutoff {
                        *value = 0.0;
                    }
                }
            }
        }

        // L1 convergence.
        let delta: f64 = current
            .iter()
            .zip(next.iter())
            .map(|(a, b)| (a - b).abs())
            .sum();

        std::mem::swap(&mut current, &mut next);

        if delta < opts.tolerance {
            break;
        }
    }

    let excluded: std::collections::HashSet<u32> = opts.exclude.iter().copied().collect();

    let mut scored: Vec<(u32, f64)> = current
        .iter()
        .enumerate()
        .filter(|(i, score)| **score > 0.0 && *i != seed_index && !excluded.contains(&(*i as u32)))
        .map(|(i, &score)| (i as u32, score))
        .collect();

    // Descending score, then by index for a stable order.
    scored.sort_by(|a, b| {
        b.1.partial_cmp(&a.1)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.0.cmp(&b.0))
    });

    scored.truncate(opts.limit as usize);
    scored
}

/// Rank candidate actors for `seed_index`.
///
/// `node_count` nodes are indexed `0..node_count`; `edges` are
/// `{from_index, to_index, weight}` triples. Returns `{:ok, [{index, score}]}`
/// sorted by descending score, or `{:error, reason}`.
///
/// Indices rather than strings keep the boundary cheap: building 30k Elixir
/// structs cost 15x more than the computation itself.
#[rustler::nif(schedule = "DirtyCpu")]
fn rank<'a>(
    env: Env<'a>,
    node_count: u32,
    edges: Vec<(u32, u32, f64)>,
    seed_index: u32,
    opts: NifOpts,
) -> NifResult<Term<'a>> {
    if !(opts.restart > 0.0 && opts.restart < 1.0) {
        return Ok((atoms::error(), (atoms::invalid_restart(), opts.restart)).encode(env));
    }

    if seed_index as usize >= node_count as usize {
        return Ok((atoms::error(), (atoms::unknown_seed(), seed_index)).encode(env));
    }

    let results = rank_impl(node_count as usize, &edges, seed_index as usize, &opts);
    Ok((atoms::ok(), results).encode(env))
}

rustler::init!("Elixir.AmicCore.Rank.Nif");
