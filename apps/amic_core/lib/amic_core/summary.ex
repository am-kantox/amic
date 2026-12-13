defmodule AmicCore.Summary do
  @moduledoc """
  A derived, shareable summary of an aggregator's graph.

  Federated Amic means aggregators helping each other: an instance with a large
  corpus can tell a smaller one what it knows. But sharing a *graph* would leak
  who follows whom — the most sensitive data Amic holds.

  This module defines what may cross that boundary instead: aggregate statistics
  and topic distributions, with no actor identities and no edges.

  ## What is shared

    * **topic distribution** — how many actors in the corpus post about each
      topic. Reveals what a community cares about, not who is in it.
    * **language distribution** — same reasoning.
    * **corpus size** — how many actors, how many follows.
    * **host list with counts** — which instances are represented and how
      heavily. This is the most granular thing shared, and it is still aggregate:
      "42 actors from mastodon.social", never which ones.

  ## What is never shared

    * actor ids
    * follow edges
    * individual topic vectors
    * anything that would let a recipient reconstruct the graph

  ## Why a k-anonymity floor

  A host with one actor in the corpus effectively identifies that actor. Hosts
  below the floor are bucketed into `"other"`, so the summary cannot be used to
  single anyone out.
  """

  @default_k 5

  @type t :: %{
          aggregator: String.t() | nil,
          generated_at: String.t(),
          actors: non_neg_integer(),
          follows: non_neg_integer(),
          topics: %{String.t() => non_neg_integer()},
          languages: %{String.t() => non_neg_integer()},
          hosts: %{String.t() => non_neg_integer()}
        }

  @doc """
  Build a summary from a graph.

  ## Options

    * `:aggregator` — the aggregator's actor id
    * `:k` — k-anonymity floor for host counts (default `#{@default_k}`)
    * `:now` — generation timestamp
  """
  @spec build(AmicCore.Graph.t(), keyword()) :: t()
  def build(%AmicCore.Graph{} = graph, opts \\ []) do
    k = Keyword.get(opts, :k, @default_k)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    %{
      aggregator: Keyword.get(opts, :aggregator),
      generated_at: DateTime.to_iso8601(now),
      actors: AmicCore.Graph.size(graph),
      follows: AmicCore.Graph.edge_count(graph),
      topics: topic_counts(graph),
      languages: language_counts(graph),
      hosts: host_counts(graph, k)
    }
  end

  defp topic_counts(graph) do
    graph.actors
    |> Map.values()
    |> Enum.flat_map(fn actor -> Map.keys(actor.topics) end)
    |> Enum.frequencies()
  end

  defp language_counts(graph) do
    graph.actors
    |> Map.values()
    |> Enum.flat_map(fn actor -> actor.langs end)
    |> Enum.frequencies()
  end

  # Hosts below the k floor are bucketed, so a summary cannot single out an
  # actor on a host with one representative.
  defp host_counts(graph, k) do
    graph.actors
    |> Map.values()
    |> Enum.map(fn actor -> actor.host || "unknown" end)
    |> Enum.frequencies()
    |> Enum.reduce(%{}, fn
      {host, count}, acc when count >= k -> Map.put(acc, host, count)
      {_host, count}, acc -> Map.update(acc, "other", count, &(&1 + count))
    end)
  end

  @doc """
  Whether a summary contains anything that could identify an individual.

  A defensive check rather than a guarantee: it looks for the shapes that would
  indicate a leak (actor ids, edge lists) rather than proving absence.
  """
  @spec safe?(t()) :: boolean()
  def safe?(summary) when is_map(summary) do
    not Enum.any?(Map.keys(summary), fn key ->
      key in [:actors_list, :edges, :follows_list, :actor_ids]
    end)
  end

  @doc """
  Convert to the JSON-LD shape defined by FEP-7e9f.

  The summary is a plain object rather than an ActivityPub activity: it is
  published at a well-known URL and fetched, not delivered.
  """
  @spec to_map(t()) :: map()
  def to_map(summary) do
    %{
      "type" => "amic:GraphSummary",
      "generatedAt" => summary.generated_at,
      "actors" => summary.actors,
      "follows" => summary.follows,
      "topics" => summary.topics,
      "languages" => summary.languages,
      "hosts" => summary.hosts
    }
    |> put_unless_nil("attributedTo", summary.aggregator)
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  @doc """
  Parse a summary received from a peer aggregator.

  Rejects anything carrying actor-level data, so a malicious peer cannot smuggle
  a graph through this channel.
  """
  @spec from_map(map()) :: {:ok, t()} | {:error, term()}
  def from_map(%{"type" => "amic:GraphSummary"} = map) do
    if Enum.any?(~w(actors_list edges follows_list actor_ids), &Map.has_key?(map, &1)) do
      {:error, :summary_contains_actor_data}
    else
      {:ok,
       %{
         aggregator: Map.get(map, "attributedTo"),
         generated_at: Map.get(map, "generatedAt") || DateTime.to_iso8601(DateTime.utc_now()),
         actors: Map.get(map, "actors", 0),
         follows: Map.get(map, "follows", 0),
         topics: Map.get(map, "topics", %{}),
         languages: Map.get(map, "languages", %{}),
         hosts: Map.get(map, "hosts", %{})
       }}
    end
  end

  def from_map(%{"type" => other}), do: {:error, {:unexpected_type, other}}
  def from_map(_), do: {:error, :missing_type}

  @doc """
  Merge several summaries into a combined view.

  Useful for a small aggregator that has learned from several larger peers: the
  topic and language distributions add up, giving a broader picture than any one
  corpus.
  """
  @spec merge([t()]) :: t()
  def merge([]), do: build(AmicCore.Graph.new())

  def merge([first | rest]) do
    Enum.reduce(rest, first, fn summary, acc ->
      %{
        acc
        | actors: acc.actors + summary.actors,
          follows: acc.follows + summary.follows,
          topics: add_counts(acc.topics, summary.topics),
          languages: add_counts(acc.languages, summary.languages),
          hosts: add_counts(acc.hosts, summary.hosts)
      }
    end)
  end

  defp add_counts(a, b) do
    Map.merge(a, b, fn _key, x, y -> x + y end)
  end
end
