//! Does a Rust-owned store actually beat per-call conversion?
//!
//! Run with `cargo run --release --example bench` from `native/amic_walk_core`.
//!
//! The claim being tested: the NIF lost because the graph crossed the boundary
//! on every call. If the store is built once and queried many times, the
//! per-query cost should be the iteration alone.

use amic_walk_core::{rank, Csr, GraphStore, Options};
use std::time::Instant;

fn build_edges(n: usize, degree: usize) -> Vec<(u32, u32, f64)> {
    let mut edges = Vec::with_capacity(n * degree);

    for i in 0..n {
        for k in 1..=degree {
            let j = (i * 7 + k * 13) % n;
            if i != j {
                edges.push((i as u32, j as u32, 1.0));
            }
        }
    }

    edges
}

fn main() {
    let opts = Options::default();

    for n in [1_000usize, 5_000, 20_000, 50_000] {
        let edges = build_edges(n, 3);

        // Per-call: rebuild the CSR every time, which is what a NIF taking the
        // graph as an argument has to do.
        let start = Instant::now();
        for _ in 0..5 {
            let _ = rank(n, &edges, 0, &opts);
        }
        let per_call = start.elapsed().as_secs_f64() * 1000.0 / 5.0;

        // Owned store: build once, then query.
        let ids: Vec<String> = (0..n).map(|i| format!("a{}", i)).collect();
        let build_start = Instant::now();
        let store = GraphStore::build(ids, &edges);
        let build_ms = build_start.elapsed().as_secs_f64() * 1000.0;

        let query_start = Instant::now();
        for _ in 0..5 {
            let _ = store.rank(0, &opts);
        }
        let per_query = query_start.elapsed().as_secs_f64() * 1000.0 / 5.0;

        println!(
            "n={:>6} edges={:>7}  per-call {:>7.2}ms  build {:>7.2}ms  per-query {:>7.2}ms  speedup {:>5.1}x",
            n,
            edges.len(),
            per_call,
            build_ms,
            per_query,
            per_call / per_query.max(0.001)
        );
    }

    // Sanity: the store and the free function agree.
    let edges = build_edges(100, 3);
    let ids: Vec<String> = (0..100).map(|i| format!("a{}", i)).collect();
    let store = GraphStore::build(ids, &edges);
    let csr = Csr::build(100, &edges);

    let direct = rank(100, &edges, 0, &opts);
    let via_store = store.rank(0, &opts);
    let via_csr = amic_walk_core::rank_with_csr(&csr, 100, 0, &opts);

    assert_eq!(direct, via_store, "store disagrees with the free function");
    assert_eq!(direct, via_csr, "csr path disagrees with the free function");
    println!("\nstore, csr and free function agree on a 100-node graph.");
}
