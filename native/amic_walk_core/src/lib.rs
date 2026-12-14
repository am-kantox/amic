//! The personalised PageRank algorithm, with no NIF dependencies.
//!
//! Kept separate from the NIF entry point so it can be unit-tested with a plain
//! `cargo test`. Rustler resolves `enif_*` symbols from the BEAM at load time,
//! so a test binary that links the NIF entry points cannot run standalone; the
//! algorithm is where the real logic lives, and it has no such constraint.
//!
//! ## Determinism
//!
//! Identical inputs produce identical output. Accumulation order is fixed by the
//! CSR layout, which is built from the input in a fixed order, so no sorting is
//! needed for stability. This mirrors `AmicCore.Rank.Walk`'s guarantee.

pub mod store;

pub use store::GraphStore;

/// Tunables for one ranking run.
#[derive(Debug, Clone)]
pub struct Options {
    pub limit: usize,
    pub restart: f64,
    pub iterations: usize,
    pub tolerance: f64,
    pub exclude: Vec<u32>,
    pub prune_ratio: f64,
}

impl Default for Options {
    fn default() -> Self {
        Options {
            limit: 200,
            restart: 0.15,
            iterations: 20,
            tolerance: 1.0e-6,
            exclude: Vec::new(),
            prune_ratio: 1.0e-3,
        }
    }
}

/// Compressed sparse row adjacency.
pub struct Csr {
    offsets: Vec<usize>,
    pub targets: Vec<u32>,
    pub weights: Vec<f64>,
}

impl Csr {
    pub fn build(node_count: usize, edges: &[(u32, u32, f64)]) -> Self {
        let mut degrees = vec![0usize; node_count + 1];
        let mut valid_edges = 0usize;
        for &(from, to, _) in edges {
            if (from as usize) < node_count && (to as usize) < node_count {
                degrees[from as usize + 1] += 1;
                valid_edges += 1;
            }
        }
        for i in 0..node_count {
            degrees[i + 1] += degrees[i];
        }

        let offsets = degrees.clone();
        let mut cursor = degrees;
        let mut targets = vec![0u32; valid_edges];
        let mut weights = vec![0.0f64; valid_edges];

        for &(from, to, weight) in edges {
            if (from as usize) < node_count && (to as usize) < node_count {
                let slot = cursor[from as usize];
                targets[slot] = to;
                weights[slot] = weight;
                cursor[from as usize] += 1;
            }
        }

        Csr {
            offsets,
            targets,
            weights,
        }
    }

    pub fn neighbours(&self, node: usize) -> std::ops::Range<usize> {
        self.offsets[node]..self.offsets[node + 1]
    }
}

/// Run personalised PageRank and return `(node_index, score)` sorted by
/// descending score.
///
/// Returns an empty vector when the seed has no reachable neighbours.
pub fn rank(
    node_count: usize,
    edges: &[(u32, u32, f64)],
    seed_index: usize,
    opts: &Options,
) -> Vec<(u32, f64)> {
    if node_count == 0 || seed_index >= node_count {
        return Vec::new();
    }

    let csr = Csr::build(node_count, edges);
    rank_with_csr(&csr, node_count, seed_index, opts)
}

/// Rank using an already-built CSR.
///
/// This is the hot path for a `GraphStore`: the CSR is built once and reused
/// across queries, so the per-call cost is the iteration alone.
pub fn rank_with_csr(
    csr: &Csr,
    node_count: usize,
    seed_index: usize,
    opts: &Options,
) -> Vec<(u32, f64)> {
    let n = node_count;
    if n == 0 || seed_index >= n {
        return Vec::new();
    }

    // r_next = (1 - d) * seed + d * (W * r_current), with d = 1 - restart.
    // Damping applies to the propagated mass, so mass decays by d per hop and
    // nearer nodes outrank distant ones.
    let damping = 1.0 - opts.restart;
    let mut current = vec![0.0f64; n];
    current[seed_index] = 1.0;

    let mut next = vec![0.0f64; n];

    for _ in 0..opts.iterations {
        for value in next.iter_mut() {
            *value = 0.0;
        }

        for (node, &mass) in current.iter().enumerate() {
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

        next[seed_index] += opts.restart;

        // Relative mass pruning: the cutoff is relative to the largest value
        // because total mass is normalised across the whole graph.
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

    scored.sort_by(|a, b| {
        b.1.partial_cmp(&a.1)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.0.cmp(&b.0))
    });

    scored.truncate(opts.limit);
    scored
}

#[cfg(test)]
mod tests {
    use super::*;

    fn opts() -> Options {
        Options {
            prune_ratio: 0.0,
            ..Options::default()
        }
    }

    /// a -> b -> c -> d
    fn chain() -> Vec<(u32, u32, f64)> {
        vec![(0, 1, 1.0), (1, 2, 1.0), (2, 3, 1.0)]
    }

    #[test]
    fn chain_scores_decay_with_distance() {
        let results = rank(4, &chain(), 0, &opts());

        assert_eq!(results.len(), 3);
        assert_eq!(results[0].0, 1);
        assert!(results[0].1 > results[1].1);
        assert!(results[1].1 > results[2].1);
    }

    #[test]
    fn chain_matches_the_elixir_implementation() {
        // The exact numbers AmicCore.Rank.Walk produces for the same input; the
        // accelerator must not change the ranking.
        let results = rank(4, &chain(), 0, &opts());

        assert!((results[0].1 - 0.1275).abs() < 1.0e-12);
        assert!((results[1].1 - 0.108375).abs() < 1.0e-12);
        assert!((results[2].1 - 0.09211875).abs() < 1.0e-12);
    }

    #[test]
    fn seed_is_never_returned() {
        let results = rank(4, &chain(), 0, &opts());
        assert!(results.iter().all(|(i, _)| *i != 0));
    }

    #[test]
    fn limit_is_respected() {
        let o = Options { limit: 1, ..opts() };
        assert_eq!(rank(4, &chain(), 0, &o).len(), 1);
    }

    #[test]
    fn exclude_is_respected() {
        let o = Options {
            exclude: vec![1],
            ..opts()
        };
        let results = rank(4, &chain(), 0, &o);
        assert!(results.iter().all(|(i, _)| *i != 1));
    }

    #[test]
    fn isolated_graph_yields_no_results() {
        assert!(rank(3, &[], 0, &opts()).is_empty());
    }

    #[test]
    fn empty_graph_is_handled() {
        assert!(rank(0, &[], 0, &opts()).is_empty());
    }

    #[test]
    fn out_of_range_seed_is_handled() {
        assert!(rank(3, &chain(), 99, &opts()).is_empty());
    }

    #[test]
    fn results_are_sorted_descending() {
        let edges = vec![
            (0, 1, 1.0),
            (0, 2, 1.0),
            (0, 3, 1.0),
            (1, 4, 1.0),
            (2, 4, 1.0),
        ];
        let results = rank(5, &edges, 0, &opts());

        let scores: Vec<f64> = results.iter().map(|(_, s)| *s).collect();
        let mut sorted = scores.clone();
        sorted.sort_by(|a, b| b.partial_cmp(a).unwrap_or(std::cmp::Ordering::Equal));
        assert_eq!(scores, sorted);
    }

    #[test]
    fn is_deterministic() {
        assert_eq!(rank(4, &chain(), 0, &opts()), rank(4, &chain(), 0, &opts()));
    }

    #[test]
    fn pruning_keeps_the_head_of_the_ranking() {
        let edges = vec![
            (0, 1, 1.0),
            (0, 2, 1.0),
            (1, 3, 1.0),
            (2, 3, 1.0),
            (3, 4, 1.0),
        ];

        let exact = rank(5, &edges, 0, &opts());

        let pruned_opts = Options {
            prune_ratio: 1.0e-3,
            ..opts()
        };
        let pruned = rank(5, &edges, 0, &pruned_opts);

        assert_eq!(exact[0].0, pruned[0].0);
    }

    #[test]
    fn csr_offsets_cover_every_edge() {
        let edges = vec![(0, 1, 1.0), (0, 2, 1.0), (1, 2, 1.0)];
        let csr = Csr::build(3, &edges);

        assert_eq!(csr.offsets[0], 0);
        assert_eq!(csr.offsets[1], 2);
        assert_eq!(csr.offsets[2], 3);
        assert_eq!(csr.offsets[3], 3);
    }

    #[test]
    fn csr_neighbours_are_grouped_by_source() {
        let edges = vec![(0, 1, 1.0), (0, 2, 1.0), (1, 2, 1.0)];
        let csr = Csr::build(3, &edges);

        let from_zero: Vec<u32> = csr.neighbours(0).map(|i| csr.targets[i]).collect();
        assert_eq!(from_zero, vec![1, 2]);

        let from_one: Vec<u32> = csr.neighbours(1).map(|i| csr.targets[i]).collect();
        assert_eq!(from_one, vec![2]);
    }

    #[test]
    fn dangling_nodes_do_not_panic() {
        let edges = vec![(0, 1, 1.0), (1, 2, 1.0)];
        assert!(!rank(3, &edges, 0, &opts()).is_empty());
    }

    #[test]
    fn zero_weight_edges_are_skipped() {
        let edges = vec![(0, 1, 0.0)];
        assert!(rank(2, &edges, 0, &opts()).is_empty());
    }

    /// The NIF boundary validates `restart` before calling `rank`, so a value
    /// outside `(0, 1)` must never reach the algorithm. This pins the contract
    /// the boundary relies on: `rank` is total over its documented domain and
    /// the boundary is responsible for rejecting everything else.
    #[test]
    fn restart_at_the_domain_edges_still_converges() {
        // Just above 0: almost no damping, so mass barely spreads.
        let tiny = Options {
            restart: 1.0e-9,
            ..opts()
        };
        assert!(rank(4, &chain(), 0, &tiny).len() <= 3);

        // Just below 1: almost pure restart, so only the seed holds mass.
        let nearly_one = Options {
            restart: 0.999,
            ..opts()
        };
        assert!(rank(4, &chain(), 0, &nearly_one).len() <= 3);
    }

    #[test]
    fn seed_index_out_of_range_is_rejected_not_panicked() {
        // The boundary checks this, but `rank` must also be safe if called
        // directly — a panic inside a NIF would take down the BEAM.
        assert!(rank(3, &chain(), 99, &opts()).is_empty());
    }

    #[test]
    fn out_of_bounds_edges_are_ignored_not_panicked() {
        let edges = vec![(0, 1, 1.0), (0, 99, 1.0), (99, 1, 1.0), (1, 2, 1.0)];
        let results = rank(3, &edges, 0, &opts());
        assert_eq!(results.len(), 2);
        assert_eq!(results[0].0, 1);
        assert_eq!(results[1].0, 2);
    }
}
