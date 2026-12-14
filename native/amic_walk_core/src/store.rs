//! A Rust-owned graph store: build the CSR once, query it many times.
//!
//! ## Why this exists
//!
//! The NIF in `amic_walk` takes the graph as an argument, which means it must be
//! converted from Elixir on every call. Measurement showed that conversion costs
//! ~300ms for 60k edges while the computation itself is ~3.6ms — the boundary
//! dominates by two orders of magnitude, so the NIF is *slower* than pure Elixir
//! above roughly 2000 actors.
//!
//! The only shape where Rust wins is when the graph lives on the Rust side:
//! built once, queried many times, never converted per call. This module is that
//! store.
//!
//! ## Cost model
//!
//! | Operation | Cost |
//! |---|---|
//! | `GraphStore::build` | O(V + E) — once |
//! | `GraphStore::rank` | O(iterations × (V + E)) — no conversion |
//!
//! The build is the same work the NIF did per call, paid once instead.

use std::collections::HashMap;

use crate::{Csr, Options};

/// A graph held in Rust, indexed for repeated queries.
///
/// Node ids are interned to `u32` on build; the caller keeps the mapping.
pub struct GraphStore {
    node_count: usize,
    csr: Csr,
    /// Reverse index: node index -> original id, for results.
    ids: Vec<String>,
    /// Forward index: original id -> node index, for O(1) lookups.
    id_to_index: HashMap<String, u32>,
}

impl GraphStore {
    /// Build a store from an id list and `{from, to, weight}` triples.
    ///
    /// Ids must be unique; a duplicate is ignored rather than panicking, because
    /// a store built from crawler output must not bring down the BEAM.
    pub fn build(ids: Vec<String>, edges: &[(u32, u32, f64)]) -> Self {
        let node_count = ids.len();
        let csr = Csr::build(node_count, edges);
        let mut id_to_index = HashMap::with_capacity(node_count);
        for (i, id) in ids.iter().enumerate() {
            id_to_index.entry(id.clone()).or_insert(i as u32);
        }

        GraphStore {
            node_count,
            csr,
            ids,
            id_to_index,
        }
    }

    /// Number of nodes in the store.
    pub fn node_count(&self) -> usize {
        self.node_count
    }

    /// Number of edges in the store.
    pub fn edge_count(&self) -> usize {
        self.csr.targets.len()
    }

    /// Resolve an id to its index, if present.
    pub fn index_of(&self, id: &str) -> Option<u32> {
        self.id_to_index.get(id).copied()
    }

    /// Rank from `seed_index`, returning `(node_index, score)` pairs.
    ///
    /// This is the hot path: the CSR is already built, so the cost is the
    /// iteration alone — no conversion, no edge-list allocation.
    pub fn rank(&self, seed_index: u32, opts: &Options) -> Vec<(u32, f64)> {
        crate::rank_with_csr(&self.csr, self.node_count, seed_index as usize, opts)
    }

    /// The id for a node index.
    pub fn id_at(&self, index: u32) -> Option<&str> {
        self.ids.get(index as usize).map(|s| s.as_str())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(n: usize) -> Vec<String> {
        (0..n).map(|i| format!("a{}", i)).collect()
    }

    /// a0 -> a1 -> a2 -> a3
    fn chain_store() -> GraphStore {
        GraphStore::build(ids(4), &[(0, 1, 1.0), (1, 2, 1.0), (2, 3, 1.0)])
    }

    #[test]
    fn reports_node_count() {
        assert_eq!(chain_store().node_count(), 4);
    }

    #[test]
    fn reports_edge_count() {
        assert_eq!(chain_store().edge_count(), 3);
    }

    #[test]
    fn resolves_ids_to_indices() {
        let store = chain_store();
        assert_eq!(store.index_of("a0"), Some(0));
        assert_eq!(store.index_of("a3"), Some(3));
        assert_eq!(store.index_of("nope"), None);
    }

    #[test]
    fn resolves_indices_to_ids() {
        let store = chain_store();
        assert_eq!(store.id_at(0), Some("a0"));
        assert_eq!(store.id_at(99), None);
    }

    #[test]
    fn ranks_without_conversion() {
        let store = chain_store();
        let results = store.rank(0, &Options::default());

        assert_eq!(results.len(), 3);
        assert_eq!(results[0].0, 1);
    }

    #[test]
    fn repeated_queries_agree() {
        let store = chain_store();
        let opts = Options::default();

        assert_eq!(store.rank(0, &opts), store.rank(0, &opts));
    }

    #[test]
    fn an_empty_store_is_safe() {
        let store = GraphStore::build(vec![], &[]);
        assert_eq!(store.node_count(), 0);
        assert!(store.rank(0, &Options::default()).is_empty());
    }

    #[test]
    fn an_out_of_range_seed_is_safe() {
        let store = chain_store();
        assert!(store.rank(99, &Options::default()).is_empty());
    }
}
