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
    path = :filename.join(:code.priv_dir(:amic_core), ~c"native/amic_walk")

    case :erlang.load_nif(path, 0) do
      :ok ->
        :ok

      {:error, {:upgrade, _}} ->
        :ok

      {:error, :reload} ->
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
    try do
      # A one-node graph with the seed present is the cheapest call that
      # succeeds. An empty graph would return {:error, {:unknown_seed, _}} and
      # be indistinguishable from a missing NIF.
      match?({:ok, _}, rank(1, [], 0, %AmicCore.Rank.Nif.Opts{limit: 1}))
    rescue
      ErlangError -> false
    end
  end

  @doc """
  Rank candidate actors for `seed`.

  Returns `{:ok, [{actor_id, score}]}` sorted by descending score, or
  `{:error, reason}` where reason is `{:unknown_seed, seed}` or
  `{:invalid_restart, value}`.

  Raises `:nif_not_loaded` if the library is missing — callers should check
  `available?/0` first, which `AmicCore.Rank.Auto` does.
  """
  @spec rank([String.t()], [AmicCore.Rank.Nif.Edge.t()], String.t(), AmicCore.Rank.Nif.Opts.t()) ::
          {:ok, [{String.t(), float()}]} | {:error, term()}
  def rank(_node_ids, _edges, _seed, _opts) do
    :erlang.nif_error(:nif_not_loaded)
  end
end
