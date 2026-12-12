defmodule AmicCore.Rank.Engine do
  @moduledoc """
  Behaviour for a ranking engine.

  This is the single most important boundary in Amic. The reference
  implementation is `AmicCore.Rank.Walk` (pure Elixir). If profiling ever shows
  the walk is a bottleneck, a Rust NIF can implement this same behaviour and be
  swapped in by configuration — without touching the crawler, storage, or
  domain model.

  ## Contract

  `rank/3` receives:

    * `graph` — an `AmicCore.Graph.t()` snapshot
    * `seed`  — the actor id to personalise from
    * `opts`  — see `t:opts/0`

  and returns `{:ok, [{actor_id, score}]}` sorted by descending score, or
  `{:error, reason}`.

  Implementations must be **deterministic**: identical inputs yield identical
  output. This makes results cacheable and week-over-week diffable.
  """

  alias AmicCore.Graph

  @typedoc """
  Options common to ranking engines.

    * `:limit` — max candidates to return (default `200`)
    * `:restart` — restart probability for a random walk (default `0.15`)
    * `:iterations` — max walk iterations (default `20`)
    * `:tolerance` — L1 convergence threshold (default `1.0e-6`)
    * `:exclude` — actor ids never to return (default `[]`)
    * `:langs` — if non-empty, hard-filter to actors sharing a language
  """
  @type opts :: [
          limit: pos_integer(),
          restart: float(),
          iterations: pos_integer(),
          tolerance: float(),
          exclude: [binary()],
          langs: [binary()]
        ]

  @doc "Rank candidate actors for `seed`."
  @callback rank(Graph.t(), binary(), opts) :: {:ok, [{binary(), float()}]} | {:error, term()}
end
