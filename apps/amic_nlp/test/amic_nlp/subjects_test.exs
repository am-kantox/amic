defmodule AmicNlp.SubjectsTest do
  use ExUnit.Case, async: false

  alias AmicNlp.{Llm, Subjects}

  defmodule FakeLlm do
    @moduledoc false
    @behaviour AmicNlp.Llm

    @impl true
    def available?, do: true

    @impl true
    def group_subjects(subjects, _opts) do
      {:ok, [%{label: "llm-grouped", subjects: subjects, description: "from llm"}]}
    end

    @impl true
    def summarise_group(_actors, _opts), do: {:ok, nil}

    @impl true
    def analyse_profile(_text, _opts), do: {:ok, []}
  end

  setup do
    original = Application.get_env(:amic_nlp, :llm)
    Application.put_env(:amic_nlp, :llm, AmicNlp.Llm.Null)

    on_exit(fn ->
      if original,
        do: Application.put_env(:amic_nlp, :llm, original),
        else: Application.delete_env(:amic_nlp, :llm)
    end)

    :ok
  end

  describe "canonical_topic/1" do
    test "returns the topic for a topic name" do
      assert Subjects.canonical_topic("rust") == "rust"
    end

    test "returns the topic for a known term" do
      assert Subjects.canonical_topic("cargo") == "rust"
    end

    test "is case-insensitive" do
      assert Subjects.canonical_topic("RUST") == "rust"
    end

    test "trims whitespace" do
      assert Subjects.canonical_topic("  cargo  ") == "rust"
    end

    test "returns nil for an unknown term" do
      assert Subjects.canonical_topic("quantum-basketweaving") == nil
    end

    test "returns nil for non-binary input" do
      assert Subjects.canonical_topic(42) == nil
    end
  end

  describe "known_subject?/1" do
    test "true for a topic" do
      assert Subjects.known_subject?("music")
    end

    test "true for a term" do
      assert Subjects.known_subject?("guitar")
    end

    test "false for an unknown term" do
      refute Subjects.known_subject?("nonsense")
    end
  end

  describe "canonicalise/1" do
    test "maps terms to topics" do
      assert Subjects.canonicalise(["cargo", "crates"]) == ["rust"]
    end

    test "keeps unknown terms as-is" do
      assert Subjects.canonicalise(["mystery"]) == ["mystery"]
    end

    test "deduplicates" do
      assert Subjects.canonicalise(["rust", "cargo"]) == ["rust"]
    end

    test "handles an empty list" do
      assert Subjects.canonicalise([]) == []
    end

    test "handles non-list input" do
      assert Subjects.canonicalise("rust") == []
    end

    test "mixes known and unknown" do
      result = Subjects.canonicalise(["cargo", "mystery"])
      assert "rust" in result
      assert "mystery" in result
    end
  end

  describe "group/2 without an LLM" do
    test "groups known terms by canonical topic" do
      assert {:ok, groups} = Subjects.group(["cargo", "crates", "guitar"])
      labels = Enum.map(groups, & &1.label)

      assert "rust" in labels
      assert "music" in labels
    end

    test "puts unknown terms in an 'other' bucket" do
      assert {:ok, groups} = Subjects.group(["mystery"])
      assert [%{label: "other", subjects: ["mystery"]}] = groups
    end

    test "separates known from unknown" do
      assert {:ok, groups} = Subjects.group(["cargo", "mystery"])
      labels = Enum.map(groups, & &1.label)

      assert "rust" in labels
      assert "other" in labels
    end

    test "returns no groups for no subjects" do
      assert {:ok, []} = Subjects.group([])
    end

    test "handles non-list input" do
      assert {:ok, []} = Subjects.group("rust")
    end
  end

  describe "group/2 with an LLM" do
    setup do
      Application.put_env(:amic_nlp, :llm, FakeLlm)
      :ok
    end

    test "delegates unknown terms to the LLM" do
      assert {:ok, groups} = Subjects.group(["mystery", "enigma"])
      llm_group = Enum.find(groups, &(&1.label == "llm-grouped"))

      assert llm_group != nil
      assert llm_group.subjects == ["mystery", "enigma"]
    end

    test "still groups known terms locally, without the LLM" do
      assert {:ok, groups} = Subjects.group(["cargo", "mystery"])
      labels = Enum.map(groups, & &1.label)

      assert "rust" in labels
      assert "llm-grouped" in labels
    end

    test "does not call the LLM when every term is known" do
      assert {:ok, groups} = Subjects.group(["cargo", "guitar"])
      refute Enum.any?(groups, &(&1.label == "llm-grouped"))
    end
  end

  describe "Llm availability reporting" do
    test "reports unavailable with the null adapter" do
      Application.put_env(:amic_nlp, :llm, AmicNlp.Llm.Null)
      refute Llm.available?()
    end

    test "reports available with a working adapter" do
      Application.put_env(:amic_nlp, :llm, FakeLlm)
      assert Llm.available?()
    end
  end
end
