alias AmicCrawl.Store.Ecto
alias AmicNlp.{Language, Profile}

{:ok, _} = Application.ensure_all_started(:amic_store)

IO.puts("Phase 2 semantic layer — end-to-end demo\n")

# 1. Real-ish post text
posts = %{
  "https://a.example/alice" => [
    "Writing rust and cargo all day, the borrow checker is finally kind to me",
    "More rust, more crates. Building with cargo and loving the ecosystem",
    "The fediverse is such a nicer place than the birdsite"
  ],
  "https://d.example/dave" => [
    "Rust cargo crates are my whole weekend",
    "Building with rust and cargo again, this language is a joy"
  ],
  "https://m.example/marta" => [
    "Cuinant pasta a la cuina, amb música de fons",
    "La recepta de la iaia és la millor, amb farina i ous"
  ]
}

# 2. Extract profiles
for {ap_id, texts} <- posts do
  profile = Profile.build(Enum.map(texts, &%{text: &1}))

  IO.puts("#{ap_id}")
  IO.puts("  topics: #{inspect(profile.topics)}")
  IO.puts("  langs:  #{inspect(profile.langs)}")
  IO.puts("  detected: #{inspect(Enum.map(texts, &Language.detect/1))}")

  :ok = Ecto.upsert_actor(%{
    id: ap_id,
    preferred_username: Path.basename(ap_id),
    name: nil,
    langs: profile.langs,
    discoverable: true
  })

  :ok = Ecto.upsert_topics(ap_id, profile.topics)
  IO.puts("")
end

# 3. Load the graph and rank
{:ok, graph} = AmicStore.GraphLoader.load_neighbourhood("https://a.example/alice", 2)

IO.puts("Graph: #{AmicCore.Graph.size(graph)} actors, #{AmicCore.Graph.edge_count(graph)} edges")

for {{from, to}, edge} <- graph.edges do
  IO.puts("  #{Path.basename(from)} -> #{Path.basename(to)} #{inspect(edge.layers)}")
end

IO.puts("\nSuggestions for alice:")

case AmicCore.Rank.Walk.rank(graph, "https://a.example/alice") do
  {:ok, candidates} ->
    AmicCore.Score.rerank(graph, "https://a.example/alice", candidates, limit: 5)
    |> Enum.each(fn {actor, score, reasons} ->
      IO.puts("  #{Path.basename(actor)} (#{Float.round(score, 4)})")
      Enum.each(reasons, &IO.puts("     - #{&1}"))
    end)

  other ->
    IO.inspect(other)
end
