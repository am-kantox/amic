defmodule AmicNlp.LlmTest do
  @moduledoc """
  Tests for the LLM behaviour, its default no-op, and graceful degradation.

  The point of these tests is that Amic must work **identically** whether or not
  an LLM is configured. Every fallback is asserted explicitly.
  """
  use ExUnit.Case, async: false

  alias AmicNlp.Llm
  alias AmicNlp.Llm.{Null, OpenAi}

  defmodule FakeLlm do
    @moduledoc false
    @behaviour AmicNlp.Llm

    @impl true
    def available?, do: true

    @impl true
    def group_subjects(subjects, _opts) do
      {:ok,
       [
         %{
           label: "systems",
           subjects: Enum.filter(subjects, &(&1 in ["rust", "cargo"])),
           description: "systems programming"
         },
         %{
           label: "web",
           subjects: Enum.filter(subjects, &(&1 in ["elixir", "phoenix"])),
           description: "web development"
         }
       ]}
    end

    @impl true
    def summarise_group(actors, _opts) do
      {:ok, "These #{length(actors)} accounts all write about systems programming."}
    end

    @impl true
    def analyse_profile(_text, _opts), do: {:ok, ["rust", "systems"]}
  end

  defmodule BrokenLlm do
    @moduledoc false
    @behaviour AmicNlp.Llm

    @impl true
    def available?, do: true

    @impl true
    def group_subjects(_subjects, _opts), do: {:error, :provider_down}

    @impl true
    def summarise_group(_actors, _opts), do: {:error, :provider_down}

    @impl true
    def analyse_profile(_text, _opts), do: {:error, :provider_down}
  end

  defmodule FailingHttp do
    @moduledoc false
    def post(_body, _opts), do: {:error, {:http_error, :timeout}}
  end

  defmodule JsonHttp do
    @moduledoc false
    def post(_body, opts) do
      {:ok, %{"choices" => [%{"message" => %{"content" => Keyword.fetch!(opts, :content)}}]}}
    end
  end

  setup do
    original = Application.get_env(:amic_nlp, :llm)
    on_exit(fn -> restore(original) end)
    :ok
  end

  defp restore(nil), do: Application.delete_env(:amic_nlp, :llm)
  defp restore(value), do: Application.put_env(:amic_nlp, :llm, value)

  defp use_llm(mod), do: Application.put_env(:amic_nlp, :llm, mod)

  describe "default configuration" do
    test "impl/0 defaults to the null adapter" do
      Application.delete_env(:amic_nlp, :llm)
      assert Llm.impl() == Null
    end

    test "available?/0 is false with the null adapter" do
      use_llm(Null)
      refute Llm.available?()
    end
  end

  describe "Null adapter" do
    test "every callback reports not_configured" do
      assert {:error, :not_configured} = Null.group_subjects(["rust"], [])
      assert {:error, :not_configured} = Null.summarise_group([], [])
      assert {:error, :not_configured} = Null.analyse_profile("text", [])
    end
  end

  describe "graceful degradation without an LLM" do
    setup do
      use_llm(Null)
      :ok
    end

    test "group_subjects falls back to a single bucket" do
      assert {:ok, [group]} = Llm.group_subjects(["rust", "elixir"])
      assert group.label == "all"
      assert group.subjects == ["rust", "elixir"]
    end

    test "group_subjects returns no groups for no subjects" do
      assert {:ok, []} = Llm.group_subjects([])
    end

    test "summarise_group returns nil" do
      assert {:ok, nil} = Llm.summarise_group([%{id: "a", topics: ["rust"]}])
    end

    test "analyse_profile returns an empty list" do
      assert {:ok, []} = Llm.analyse_profile("some text")
    end

    test "never raises" do
      assert {:ok, _} = Llm.group_subjects(["a"])
      assert {:ok, _} = Llm.summarise_group([])
      assert {:ok, _} = Llm.analyse_profile("")
    end
  end

  describe "with a working adapter" do
    setup do
      use_llm(FakeLlm)
      :ok
    end

    test "available? is true" do
      assert Llm.available?()
    end

    test "group_subjects returns the adapter's groups" do
      assert {:ok, groups} = Llm.group_subjects(["rust", "cargo", "elixir", "phoenix"])
      assert length(groups) == 2
      assert Enum.map(groups, & &1.label) == ["systems", "web"]
    end

    test "summarise_group returns the adapter's summary" do
      assert {:ok, summary} = Llm.summarise_group([%{id: "a"}, %{id: "b"}])
      assert summary =~ "systems programming"
    end

    test "analyse_profile returns the adapter's subjects" do
      assert {:ok, ["rust", "systems"]} = Llm.analyse_profile("text about rust")
    end
  end

  describe "with a failing adapter" do
    setup do
      use_llm(BrokenLlm)
      :ok
    end

    test "group_subjects degrades to a single bucket" do
      assert {:ok, [group]} = Llm.group_subjects(["rust"])
      assert group.label == "all"
    end

    test "summarise_group degrades to nil" do
      assert {:ok, nil} = Llm.summarise_group([%{id: "a"}])
    end

    test "analyse_profile degrades to an empty list" do
      assert {:ok, []} = Llm.analyse_profile("text")
    end
  end

  describe "OpenAi adapter availability" do
    test "is unavailable without an api key" do
      Application.put_env(:amic_nlp, OpenAi, api_key: nil)
      refute OpenAi.available?()
    end

    test "is unavailable with an empty api key" do
      Application.put_env(:amic_nlp, OpenAi, api_key: "")
      refute OpenAi.available?()
    end

    test "is available with an api key" do
      Application.put_env(:amic_nlp, OpenAi, api_key: "sk-test")
      assert OpenAi.available?()
    end
  end

  describe "OpenAi adapter parsing" do
    setup do
      Application.put_env(:amic_nlp, OpenAi, api_key: "sk-test")
      :ok
    end

    test "groups a well-formed response" do
      content =
        ~S({"groups":[{"label":"systems","subjects":["rust","cargo"],"description":"d"}]})

      assert {:ok, [group]} =
               OpenAi.group_subjects(["rust"], http_client: JsonHttp, content: content)

      assert group.label == "systems"
      assert group.subjects == ["rust", "cargo"]
    end

    test "strips a fenced code block around the JSON" do
      content = "```json\n{\"groups\":[{\"label\":\"a\",\"subjects\":[\"rust\"]}]}\n```"

      assert {:ok, [group]} =
               OpenAi.group_subjects(["rust"], http_client: JsonHttp, content: content)

      assert group.label == "a"
    end

    test "normalises subject terms" do
      content = ~S({"groups":[{"label":"a","subjects":["Rust"," rust ","","CARGO"]}]})

      assert {:ok, [group]} =
               OpenAi.group_subjects(["rust"], http_client: JsonHttp, content: content)

      assert group.subjects == ["rust", "cargo"]
    end

    test "returns an error for invalid JSON" do
      assert {:error, {:invalid_json, _}} =
               OpenAi.group_subjects(["rust"], http_client: JsonHttp, content: "not json")
    end

    test "returns an error when groups are missing" do
      assert {:error, :missing_groups} =
               OpenAi.group_subjects(["rust"], http_client: JsonHttp, content: ~S({"x":1}))
    end

    test "returns an error on transport failure" do
      assert {:error, {:http_error, :timeout}} =
               OpenAi.group_subjects(["rust"], http_client: FailingHttp)
    end

    test "parses subjects" do
      content = ~S({"subjects":["Rust","Systems"]})

      assert {:ok, ["rust", "systems"]} =
               OpenAi.analyse_profile("text", http_client: JsonHttp, content: content)
    end

    test "summarises a group" do
      content = "They all write about systems programming."

      assert {:ok, summary} =
               OpenAi.summarise_group([%{id: "a", topics: ["rust"]}],
                 http_client: JsonHttp,
                 content: content
               )

      assert summary == "They all write about systems programming."
    end

    test "summarises a profile into a sentence and normalised topics" do
      content = """
      ```json
      {"summary":"Posts about Linux kernels, Rust tooling, and self-hosted Fediverse servers.","topics":["Linux","Rust","Fediverse"]}
      ```
      """

      assert {:ok, %{summary: summary, topics: ["linux", "rust", "fediverse"]}} =
               OpenAi.summarise_profile("- building a rust kernel module on linux",
                 http_client: JsonHttp,
                 content: content
               )

      assert summary ==
               "Posts about Linux kernels, Rust tooling, and self-hosted Fediverse servers."
    end

    test "returns an error when profile summary is malformed" do
      assert {:error, :invalid_profile_summary} =
               OpenAi.summarise_profile("text",
                 http_client: JsonHttp,
                 content: ~S({"summary":""})
               )
    end

    test "keeps a 200-300 word summary intact rather than truncating at 200 chars" do
      long = String.duplicate("Deploying Elixir services on Linux. ", 60)
      content = Jason.encode!(%{"summary" => long, "topics" => ["linux"]})

      assert {:ok, %{summary: summary}} =
               OpenAi.summarise_profile("- some posts",
                 http_client: JsonHttp,
                 content: content
               )

      assert String.length(summary) > 200
      assert String.length(summary) <= 2_500
    end

    test "caps a runaway summary at the maximum length" do
      huge = String.duplicate("a ", 5_000)
      content = Jason.encode!(%{"summary" => huge, "topics" => ["linux"]})

      assert {:ok, %{summary: summary}} =
               OpenAi.summarise_profile("- some posts",
                 http_client: JsonHttp,
                 content: content
               )

      assert String.length(summary) == 2_500
    end

    test "passes the language hint through to the prompt" do
      parent = self()

      defmodule CapturingHttp do
        def post(body, _opts) do
          send(self(), {:prompt, body})

          {:ok,
           %{
             "choices" => [
               %{"message" => %{"content" => ~S({"summary":"ok","topics":["linux"]})}}
             ]
           }}
        end
      end

      {:ok, _} =
        OpenAi.summarise_profile("- посты на русском",
          http_client: CapturingHttp,
          lang: "ru"
        )

      assert_received {:prompt, body}
      prompt = body.messages |> hd() |> Map.get(:content)
      assert prompt =~ "the posts are in ru"
      assert prompt =~ "SAME language as the posts"
      assert prompt =~ "200-300 words"
      _ = parent
    end

    test "returns an error for an unexpected response shape" do
      defmodule WeirdHttp do
        def post(_body, _opts), do: {:ok, %{"unexpected" => true}}
      end

      assert {:error, {:unexpected_response, _}} =
               OpenAi.group_subjects(["rust"], http_client: WeirdHttp)
    end
  end
end
