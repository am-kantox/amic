//! A Rust-owned graph store, exposed as a NIF resource.
//!
//! ## Why this exists
//!
//! The `rank` NIF takes the graph as an argument, so the graph crosses the
//! BEAM/NIF boundary on every call. Measurement showed that Elixir-side
//! conversion dominates: building 60k tuples costs ~300ms while the computation
//! is ~3.6ms. The NIF is therefore *slower* than pure Elixir above roughly 2000
//! actors.
//!
//! `build_store` converts once and returns an opaque resource. `store_rank`
//! queries it with no conversion at all. That is the only shape where Rust wins.
//!
//! ## Lifetime
//!
//! The resource is owned by the BEAM and freed when garbage collected, so the
//! caller does not manage memory. A store is immutable once built — rebuilding
//! means building a new one, which keeps queries lock-free.

use amic_walk_core::{GraphStore, Options};
use rustler::{Encoder, Env, NifResult, ResourceArc, Term};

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

/// The opaque handle Elixir holds.
pub struct StoreResource {
    store: GraphStore,
}

#[rustler::resource_impl]
impl rustler::Resource for StoreResource {}

/// Build a store from interned ids and `{from, to, weight}` triples.
///
/// The ids are kept for `id_at/2`; the caller keeps the index mapping.
#[rustler::nif(schedule = "DirtyCpu")]
fn build_store(ids: Vec<String>, edges: Vec<(u32, u32, f64)>) -> ResourceArc<StoreResource> {
    ResourceArc::new(StoreResource {
        store: GraphStore::build(ids, &edges),
    })
}

/// Rank from a store, without converting the graph.
#[rustler::nif(schedule = "DirtyCpu")]
fn store_rank<'a>(
    env: Env<'a>,
    store: ResourceArc<StoreResource>,
    seed_index: u32,
    opts: NifOpts,
) -> NifResult<Term<'a>> {
    if !(opts.restart > 0.0 && opts.restart < 1.0) {
        return Ok((atoms::error(), (atoms::invalid_restart(), opts.restart)).encode(env));
    }

    if (seed_index as usize) >= store.store.node_count() {
        return Ok((atoms::error(), (atoms::unknown_seed(), seed_index)).encode(env));
    }

    let results = store.store.rank(seed_index, &opts.into());
    Ok((atoms::ok(), results).encode(env))
}

/// Node count of a store.
#[rustler::nif]
fn store_size(store: ResourceArc<StoreResource>) -> usize {
    store.store.node_count()
}

/// Edge count of a store.
#[rustler::nif]
fn store_edges(store: ResourceArc<StoreResource>) -> usize {
    store.store.edge_count()
}

/// The id at a node index.
#[rustler::nif]
fn store_id_at(store: ResourceArc<StoreResource>, index: u32) -> Option<String> {
    store.store.id_at(index).map(|s| s.to_string())
}

/// Resolve an id to its index.
#[rustler::nif]
fn store_index_of(store: ResourceArc<StoreResource>, id: String) -> Option<u32> {
    store.store.index_of(&id)
}

// No `rustler::init!` here: a shared library has exactly one NIF entry point,
// declared in `lib.rs`. These functions are registered there.
