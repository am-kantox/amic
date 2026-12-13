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
//! iteration is O(V + E). In Elixir that is a lot of small map operations; in
//! Rust it is a flat array sweep.
//!
//! ## Structure
//!
//! The algorithm lives in the `amic_walk_core` crate, which has no NIF
//! dependencies and is unit-tested with a plain `cargo test`. This crate is only
//! the boundary: decoding arguments, validating them, and encoding the result.
//!
//! Splitting them matters because Rustler resolves `enif_*` symbols from the
//! BEAM at load time, so a test binary that links the NIF entry points cannot
//! run standalone.
//!
//! ## Boundary cost
//!
//! Edges cross as `{from_index, to_index, weight}` tuples with interned integer
//! indices, not as structs or strings. Building 30k Elixir structs to hand to
//! Rust cost 15x more than the computation itself; integer tuples are far
//! cheaper.
//!
//! ## Determinism
//!
//! Identical inputs produce identical output, matching `AmicCore.Rank.Walk`.

use amic_walk_core::{rank as rank_impl, Options};
use rustler::{Encoder, Env, NifResult, Term};

pub mod store;

mod atoms {
    rustler::atoms! {
        ok,
        error,
        unknown_seed,
        invalid_restart,
    }
}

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

impl From<NifOpts> for Options {
    fn from(o: NifOpts) -> Self {
        Options {
            limit: o.limit as usize,
            restart: o.restart,
            iterations: o.iterations as usize,
            tolerance: o.tolerance,
            exclude: o.exclude,
            prune_ratio: o.prune_ratio,
        }
    }
}

/// Rank candidate actors for `seed_index`.
///
/// `node_count` nodes are indexed `0..node_count`; `edges` are
/// `{from_index, to_index, weight}` triples. Returns `{:ok, [{index, score}]}`
/// sorted by descending score, or `{:error, reason}`.
///
/// ## Why the error paths return `Ok`
///
/// `NifResult<Term>` is a `Result` over *NIF mechanics*, not over the operation.
/// `Ok(term)` means "the NIF call itself completed and here is the term to hand
/// back to Elixir"; `Err` is reserved for Rustler-level failures such as a bad
/// argument decode, which raise in Elixir.
///
/// A domain error is therefore `Ok((atoms::error(), reason).encode(env))` — the
/// outer `Ok` says the call worked, and the inner tuple is the `{:error, reason}`
/// the Elixir caller pattern-matches on. Returning `Err` here would raise
/// instead of returning a tuple, which is the wrong contract.
///
/// This reads like a bug at a glance, which is why it is spelled out.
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

    if seed_index >= node_count {
        return Ok((atoms::error(), (atoms::unknown_seed(), seed_index)).encode(env));
    }

    let results = rank_impl(
        node_count as usize,
        &edges,
        seed_index as usize,
        &opts.into(),
    );

    Ok((atoms::ok(), results).encode(env))
}

rustler::init!("Elixir.AmicCore.Rank.Nif");
