defmodule AmicApi.Suggestions do
  @moduledoc """
  Serves FEP-7e9f suggestion requests from the persisted graph.

  This is the layer that makes the specification reachable: it takes an
  `AmicCore.Request`, loads the relevant slice of the graph, ranks it, and
  returns an `AmicCore.Suggestion` ready to serialise.

  ## Pipeline

      Request -> GraphLoader.load_neighbourhood -> Walk.rank_request
              -> Score.rerank -> Suggestion.new

  ## Why a separate module

  The HTTP layer should not know how ranking works, and the ranking layer should
  not know about HTTP. This module is the seam: it is pure enough to test
  without a server, and the Plug only does request parsing and serialisation.
  """

  alias AmicCore.Rank.Walk
  alias AmicCore.{Request, Score, Suggestion}
  alias AmicStore.GraphLoader

  @default_depth 2

  @doc """
  Produce a suggestion collection for `request`.

  ## Options

    * `:depth` — neighbourhood hop count (default `#{@default_depth}`)
    * `:aggregator` — the aggregator actor id, emitted as `attributedTo`
    * `:candidate_limit` — walk candidates before re-ranking (default `200`)
  """
  @spec for_request(Request.t(), keyword()) ::
          {:ok, Suggestion.t()} | {:error, term()}
  def for_request(%Request{} = request, opts \\ []) do
    depth = Keyword.get(opts, :depth, @default_depth)

    case GraphLoader.load_neighbourhood(request.person_of_interest, depth) do
      {:error, :not_found} ->
        {:error, :person_of_interest_not_found}

      {:ok, graph} ->
        rank(graph, request, opts)
    end
  end

  defp rank(graph, request, opts) do
    candidate_limit = Keyword.get(opts, :candidate_limit, 200)

    case Walk.rank_request(graph, request, limit: candidate_limit) do
      {:error, reason} ->
        {:error, reason}

      {:ok, candidates} ->
        ranked =
          Score.rerank(graph, request.person_of_interest, candidates,
            subjects: request.subjects,
            limit: candidate_limit,
            instance_health: instance_health(opts)
          )

        {:ok,
         Suggestion.new(request.person_of_interest, ranked,
           aggregator: Keyword.get(opts, :aggregator),
           limit: request.limit
         )}
    end
  end

  # Health is a refinement, not a requirement: an empty map makes the signal drop
  # out entirely rather than penalising everyone equally.
  defp instance_health(opts) do
    case Keyword.get(opts, :instance_health) do
      nil ->
        case AmicApi.GraphCache.fetch(:instance_health, fn ->
               {:ok, AmicStore.InstanceHealth.scores()}
             end) do
          {:ok, scores} -> scores
          _ -> %{}
        end

      health ->
        health
    end
  end

  @doc """
  Register an opt-out for `actor_id`.

  Per FEP-7e9f, an opted-out actor is excluded from all future suggestions,
  including those generated for other people.
  """
  @spec opt_out(String.t()) :: :ok | {:error, term()}
  def opt_out(actor_id) when is_binary(actor_id) do
    with :ok <- AmicStore.OptOut.register(actor_id) do
      # An hour-old suggestion list that still names this actor would break the
      # promise the opt-out makes, so cached answers mentioning them go now
      # rather than at the next expiry.
      AmicApi.GraphCache.invalidate_actor(actor_id)
      :ok
    end
  end

  @doc """
  Whether `actor_id` has opted out.
  """
  @spec opted_out?(String.t()) :: boolean()
  def opted_out?(actor_id) when is_binary(actor_id) do
    AmicStore.OptOut.opted_out?(actor_id)
  end
end
