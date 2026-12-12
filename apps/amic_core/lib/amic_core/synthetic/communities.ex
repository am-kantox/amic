defmodule AmicCore.Synthetic.Communities do
  @moduledoc """
  A synthetic graph of two communities joined by a single connector.

  `AmicCore.Synthetic.build/1` produces a densely interconnected graph where
  almost everyone follows almost everyone. That is useful for testing ranking
  mechanics, but it has no *structure* — there are no communities, so there are
  no bridges.

  This generator produces the shape bridges exist for: two tight clusters with
  one node between them. It is deterministic, so fixtures are reproducible.

  ## Shape

      community A (n actors, ring + chords)  -- connector --  community B

  The connector is the only path between the clusters, so it has the highest
  betweenness centrality, and an actor in one cluster shares no subscriptions
  with an actor in the other.
  """

  alias AmicCore.Graph

  @doc """
  Build a two-community graph.

  ## Options

    * `:per_community` — actors in each cluster (default `20`)
    * `:langs` — language tags to cycle through (default `["ca", "en"]`)
    * `:topics` — topics to cycle through
  """
  @spec build(keyword()) :: Graph.t()
  def build(opts \\ []) do
    per = Keyword.get(opts, :per_community, 20)
    langs = Keyword.get(opts, :langs, ["ca", "en"])
    topics = Keyword.get(opts, :topics, ["rust", "music"])

    graph =
      Enum.reduce(1..per, Graph.new(), fn i, acc ->
        acc
        |> Graph.put_actor(
          id: "a#{i}",
          langs: [Enum.at(langs, 0)],
          topics: %{
            Enum.at(topics, 0) => 1.0
          }
        )
        |> Graph.put_actor(
          id: "b#{i}",
          langs: [Enum.at(langs, 1)],
          topics: %{
            Enum.at(topics, 1) => 1.0
          }
        )
      end)
      |> Graph.put_actor(id: "connector", langs: langs, topics: %{})

    graph
    |> ring("a", per)
    |> ring("b", per)
    |> Graph.add_edge("a1", "connector", :social)
    |> Graph.add_edge("connector", "b1", :social)
  end

  # A ring plus chords: dense enough to be a community, sparse enough that the
  # connector is the only route between clusters.
  defp ring(graph, prefix, per) do
    Enum.reduce(1..per, graph, fn i, acc ->
      acc
      |> Graph.add_edge("#{prefix}#{i}", "#{prefix}#{rem(i, per) + 1}", :social)
      |> Graph.add_edge("#{prefix}#{i}", "#{prefix}#{rem(i + 1, per) + 1}", :social)
    end)
  end
end
