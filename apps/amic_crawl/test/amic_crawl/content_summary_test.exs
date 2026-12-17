defmodule AmicCrawl.ContentSummaryTest do
  use ExUnit.Case, async: false

  alias AmicCrawl.ContentSummary
  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicStore.{Actor, Repo}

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
    def summarise_profile(_text, _opts) do
      {:ok,
       %{
         summary: "Posts about Linux administration, Elixir services, and photography.",
         topics: ["linux", "elixir", "photography"]
       }}
    end
  end

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    original = Application.get_env(:amic_nlp, :llm)

    on_exit(fn ->
      if original,
        do: Application.put_env(:amic_nlp, :llm, original),
        else: Application.delete_env(:amic_nlp, :llm)
    end)

    :ok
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
    ap_id = "https://example.org/users/summarised"

    :ok =
      EctoStore.upsert_actor(%{
        id: ap_id,
        preferred_username: "summarised",
        name: "Summarised",
        langs: [],
        discoverable: true,
        opted_out: false
      })

    posts = [
      %{
        text:
          "<p>Deploying Elixir services on Linux and shooting 35mm film photography this weekend.</p>"
      }
    ]

    assert {:ok, %{summary: summary, topics: ["linux", "elixir", "photography"]}} =
             ContentSummary.maybe_summarise(ap_id, posts)

    actor = Repo.get_by!(Actor, ap_id: ap_id)
    assert actor.content_summary == summary
    assert %DateTime{} = actor.summary_updated_at
  end
end
