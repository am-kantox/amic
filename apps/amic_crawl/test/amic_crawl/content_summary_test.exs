defmodule AmicCrawl.ContentSummaryTest do
  use ExUnit.Case, async: false

  alias AmicCrawl.ContentSummary
  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicStore.{Actor, Repo}
  alias Ecto.Adapters.SQL.Sandbox

  # Records every call so tests can assert the cache prevented an LLM round-trip.
  defmodule FakeLlm do
    @behaviour AmicNlp.Llm

    @impl true
    def available?, do: true

    @impl true
    def group_subjects(_, _), do: {:error, :unused}

    @impl true
    def summarise_group(_, _), do: {:error, :unused}

    @impl true
    def analyse_profile(_, _), do: {:error, :unused}

    @impl true
    def summarise_profile(text, opts) do
      lang = Keyword.get(opts, :lang, "en")

      send(self(), {:llm_called, lang})

      {:ok,
       %{
         summary: summary_for(lang, text),
         topics: ["linux", "elixir", "photography"]
       }}
    end

    # A summary long enough to satisfy the 200-300 word target, in the language
    # of the posts it summarises.
    defp summary_for("ru", _text) do
      Enum.join(
        List.duplicate("Пишет о развёртывании сервисов на Elixir и Linux.", 35),
        " "
      )
    end

    defp summary_for(_lang, _text) do
      Enum.join(
        List.duplicate("Posts about deploying Elixir services on Linux.", 35),
        " "
      )
    end
  end

  # Fails the test if the LLM is reached at all.
  defmodule NeverCalledLlm do
    @behaviour AmicNlp.Llm

    @impl true
    def available?, do: true

    @impl true
    def group_subjects(_, _), do: {:error, :unused}

    @impl true
    def summarise_group(_, _), do: {:error, :unused}

    @impl true
    def analyse_profile(_, _), do: {:error, :unused}

    @impl true
    def summarise_profile(_text, _opts) do
      send(self(), :llm_should_not_be_called)
      {:error, :unexpected_call}
    end
  end

  setup do
    :ok = Sandbox.checkout(Repo)
    original = Application.get_env(:amic_nlp, :llm)

    on_exit(fn ->
      if original,
        do: Application.put_env(:amic_nlp, :llm, original),
        else: Application.delete_env(:amic_nlp, :llm)
    end)

    :ok
  end

  defp insert_actor(ap_id) do
    :ok =
      EctoStore.upsert_actor(%{
        id: ap_id,
        preferred_username: "summarised",
        name: "Summarised",
        langs: [],
        discoverable: true,
        opted_out: false
      })

    ap_id
  end

  defp english_posts(count \\ 4) do
    for i <- 1..count do
      %{
        text:
          "<p>Deploying Elixir services on Linux and shooting 35mm film photography this weekend, part #{i}.</p>",
        langs: ["en"]
      }
    end
  end

  defp russian_posts(count) do
    for i <- 1..count do
      %{
        text:
          "<p>Разворачиваю сервисы на Elixir и Linux, а также снимаю на плёнку в выходные, часть #{i}.</p>",
        langs: ["ru"]
      }
    end
  end

  test "skips cleanly when no LLM is configured" do
    Application.put_env(:amic_nlp, :llm, AmicNlp.Llm.Null)

    assert {:skipped, []} =
             ContentSummary.maybe_summarise("https://example.org/users/alice", [
               %{text: "Writing some Rust and Elixir services on Linux today."}
             ])
  end

  test "persists content_summary and returns LLM topics when configured" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/summarised")

    assert {:ok, %{summary: summary, topics: ["linux", "elixir", "photography"]}} =
             ContentSummary.maybe_summarise(ap_id, english_posts())

    actor = Repo.get_by!(Actor, ap_id: ap_id)
    assert actor.content_summary == summary
    assert %DateTime{} = actor.summary_updated_at
  end

  test "produces a summary within the 200-300 word target" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/length")

    {:ok, %{summary: summary}} = ContentSummary.maybe_summarise(ap_id, english_posts())

    word_count = summary |> String.split(~r/\s+/, trim: true) |> length()
    assert word_count >= 200
    assert word_count <= 300
  end

  test "produces exactly one summary for a single-language account" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/monolingual")

    assert {:ok, %{summaries: summaries}} =
             ContentSummary.maybe_summarise(ap_id, english_posts())

    assert Map.keys(summaries) == ["en"]
  end

  test "produces one summary per language for a multilingual account" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/multilingual")

    assert {:ok, %{summaries: summaries, summary: dominant}} =
             ContentSummary.maybe_summarise(ap_id, english_posts(4) ++ russian_posts(3))

    assert Enum.sort(Map.keys(summaries)) == ["en", "ru"]
    # The dominant language (4 English posts vs 3 Russian) owns `content_summary`.
    assert dominant == summaries["en"]

    actor = Repo.get_by!(Actor, ap_id: ap_id)
    assert actor.summary_langs["en"] == summaries["en"]
    assert actor.summary_langs["ru"] == summaries["ru"]
  end

  test "writes each summary in the language of the posts it summarises" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/language-fidelity")

    {:ok, %{summaries: summaries}} =
      ContentSummary.maybe_summarise(ap_id, english_posts(4) ++ russian_posts(3))

    assert summaries["en"] =~ "Posts about deploying Elixir services"
    assert summaries["ru"] =~ "Пишет о развёртывании сервисов"
  end

  test "returns the cached summary within the TTL without calling the LLM" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/cached")

    assert {:ok, %{summary: summary}} = ContentSummary.maybe_summarise(ap_id, english_posts())
    assert_received {:llm_called, _lang}

    # Second call within the TTL must not reach the LLM.
    Application.put_env(:amic_nlp, :llm, NeverCalledLlm)

    assert {:cached, %{summary: cached}} = ContentSummary.maybe_summarise(ap_id, english_posts())
    assert cached == summary
    refute_received :llm_should_not_be_called
  end

  test "regenerates the summary once the TTL has elapsed" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/expired")

    assert {:ok, _} = ContentSummary.maybe_summarise(ap_id, english_posts())

    # Move the reference clock past the TTL.
    later = DateTime.add(DateTime.utc_now(), ContentSummary.ttl_days() * 86_400 + 60, :second)

    assert {:ok, _} = ContentSummary.maybe_summarise(ap_id, english_posts(), now: later)
    assert_received {:llm_called, _lang}
  end

  test "summary_fresh?/1 reports whether a cached summary is still valid" do
    Application.put_env(:amic_nlp, :llm, FakeLlm)
    ap_id = insert_actor("https://example.org/users/freshness")

    refute ContentSummary.summary_fresh?(ap_id)

    {:ok, _} = ContentSummary.maybe_summarise(ap_id, english_posts())
    assert ContentSummary.summary_fresh?(ap_id)

    later = DateTime.add(DateTime.utc_now(), ContentSummary.ttl_days() * 86_400 + 60, :second)
    refute ContentSummary.summary_fresh?(ap_id, now: later)
  end

  test "defaults the TTL to seven days" do
    assert ContentSummary.ttl_days() == 7
  end
end
