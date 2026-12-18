defmodule AmicCore.Rank.Nif do
  @moduledoc """
  Rust NIF binding for the personalised PageRank walk.

  This is the accelerator that `AmicCore.Rank.Engine` was designed to allow. It
  implements the same algorithm as `AmicCore.Rank.Walk` and returns the same
  results, but the iteration runs over flat arrays instead of Elixir maps.

  ## Why it exists

  Profiling showed the walk dominates ranking cost and scales with graph size: a
  personalised walk spreads probability over every reachable node, so each
  iteration is O(V + E). In Elixir that is a lot of small map operations; in Rust
  it is a flat array sweep.

  ## Loading

  The NIF is loaded lazily and defensively. If the shared library is missing — a
  checkout without a Rust toolchain, a platform without a prebuilt binary —
  `available?/0` returns `false` and callers fall back to
  `AmicCore.Rank.Walk`. **Amic never requires Rust to run.**

  ## Determinism

  Identical inputs produce identical output, matching `AmicCore.Rank.Walk`'s
  guarantee. Accumulation order is fixed by the compressed-sparse-row layout,
  which is built from the input in a fixed order.
  """

  require Logger

  @on_load :load_nif

  @doc false
  # Loads the shared library at module load. A failure is not fatal: the module
  # stays defined and `available?/0` reports false, so the pure-Elixir engine
  # can be used instead.
  #
  # `{:upgrade, _}` means the library is already loaded under this name — which
  # happens when the module is recompiled while a previous copy is live. That is
  # success from our point of view, not failure.
  def load_nif do
    path = :filename.join(:code.priv_dir(:amic_core), ~C"native/amic_walk")

    case :erlang.load_nif(path, 0) do
      :ok ->
        :ok

      {:error, {:upgrade, _}} ->
        :ok

      {:error, {:reload, _}} ->
        :ok

      {:error, reason} ->
        Logger.debug("amic: Rust walk NIF not loaded (#{inspect(reason)}); using Elixir")
        :ok
    end
  end

  @doc """
  Whether the NIF is loaded and usable.

  Callers should check this before calling `rank/4`; a missing library is a
  normal deployment state, not an error.

  This probes by calling the NIF rather than by trusting `@on_load`, because
  `@on_load` can report `{:upgrade, _}` when the module is recompiled while a
  previous copy is live — and in that case the NIF functions are not bound.
  """
  @spec available?() :: boolean()
  def available? do
    # A one-node graph with the seed present is the cheapest call that
    # succeeds. An empty graph would return {:error, {:unknown_seed, _}} and
    # be indistinguishable from a missing NIF.
    match?({:ok, _}, rank(1, [], 0, %AmicCore.Rank.Nif.Opts{limit: 1}))
  rescue
    ErlangError -> false
  end

  @doc """
  Rank candidate actors for `seed`.

  Returns `{:ok, [{actor_id, score}]}` sorted by descending score, or
  `{:error, reason}` where reason is `{:unknown_seed, seed}` or
  `{:invalid_restart, value}`.

  Raises `:nif_not_loaded` if the library is missing — callers should check
  `available?/0` first, which `AmicCore.Rank.Auto` does.
  """
  @spec rank(
          non_neg_integer(),
          [{non_neg_integer(), non_neg_integer(), float()}],
          non_neg_integer(),
          AmicCore.Rank.Nif.Opts.t()
        ) :: {:ok, [{non_neg_integer(), float()}]} | {:error, term()}
  def rank(_num_nodes, _edges, _seed_index, _opts) do
    :erlang.nif_error(:nif_not_loaded)
  end

  # --- Rust-owned store ------------------------------------------------------
  #
  # `rank/4` above takes the graph as an argument, so the graph crosses the
  # BEAM/NIF boundary on every call — and measurement showed that conversion
  # dominates (300ms of Elixir tuple building against 3.6ms of Rust compute).
  #
  # The functions below are the shape where Rust wins: build once, query many
  # times, no per-call conversion. They live in this module rather than a
  # separate one because a shared library binds to exactly one Elixir module.

  @doc """
  Build a store from interned ids and `{from, to, weight}` triples.

  The returned reference is owned by the BEAM and freed on garbage collection.
  """
  @spec build_store([String.t()], [{non_neg_integer(), non_neg_integer(), float()}]) ::
          reference()
  def build_store(_ids, _edges), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Rank from a store by seed index, returning `[{index, score}]`.

  No conversion: the CSR is already built.
  """
  @spec store_rank(reference(), non_neg_integer(), AmicCore.Rank.Nif.Opts.t()) ::
          {:ok, [{non_neg_integer(), float()}]} | {:error, term()}
  def store_rank(_store, _seed_index, _opts), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Node count of a store."
  @spec store_size(reference()) :: non_neg_integer()
  def store_size(_store), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Edge count of a store."
  @spec store_edges(reference()) :: non_neg_integer()
  def store_edges(_store), do: :erlang.nif_error(:nif_not_loaded)

  @doc "The id at a node index."
  @spec store_id_at(reference(), non_neg_integer()) :: String.t() | nil
  def store_id_at(_store, _index), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Resolve an id to its index."
  @spec store_index_of(reference(), String.t()) :: non_neg_integer() | nil
  def store_index_of(_store, _id), do: :erlang.nif_error(:nif_not_loaded)
end
