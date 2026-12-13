defmodule AmicCore.ExplainTest do
  @moduledoc """
  Tests for "why not" explanations.

  A recommender that only says "here are ten names" is impossible to debug. Each
  reason here corresponds to a filter the ranking code actually applies, so the
  explanation cannot drift from the behaviour.
  """
  use ExUnit.Case, async: true

  alias AmicCore.{Explain, Graph}

  @seed "https://a.example/seed"

  defp graph do
    Graph.new()
    |> Graph.put_actor(id: @seed, langs: ["ca"], topics: %{"rust" => 1.0})
    |> Graph.put_actor(id: "https://b.example/ok", langs: ["ca"], topics: %{"rust" => 1.0})
    |> Graph.put_actor(id: "https://b.example/opted_out", langs: ["ca"], opted_out: true)
    |> Graph.put_actor(id: "https://b.example/hidden", langs: ["ca"], discoverable: false)
    |> Graph.put_actor(id: "https://b.example/dormant", langs: ["ca"], active?: false)
    |> Graph.put_actor(id: "https://b.example/english", langs: ["en"], topics: %{"rust" => 1.0})
    |> Graph.put_actor(id: "https://b.example/music", langs: ["ca"], topics: %{"music" => 1.0})
    # The seed follows "ok" only. The others are reachable through it, so they
    # are genuine candidates rather than "already followed".
    |> Graph.add_edge(@seed, "https://b.example/ok", :social)
    |> Graph.add_edge("https://b.example/ok", "https://b.example/english", :social)
    |> Graph.add_edge("https://b.example/ok", "https://b.example/music", :social)
  end

  describe "why_not/4 reasons" do
    test "reports :self for the person of interest" do
      e = Explain.why_not(graph(), @seed, @seed)
      assert e.reason == :self
      refute e.suggested?
    end

    test "reports :excluded when the caller excluded the actor" do
      e =
        Explain.why_not(graph(), @seed, "https://b.example/ok", exclude: ["https://b.example/ok"])

      assert e.reason == :excluded
    end

    test "reports :unknown_actor for an actor not in the graph" do
      e = Explain.why_not(graph(), @seed, "https://nope.example/x")
      assert e.reason == :unknown_actor
    end

    test "reports :opted_out" do
      e = Explain.why_not(graph(), @seed, "https://b.example/opted_out")
      assert e.reason == :opted_out
    end

    test "reports :not_discoverable" do
      e = Explain.why_not(graph(), @seed, "https://b.example/hidden")
      assert e.reason == :not_discoverable
    end

    test "reports :inactive" do
      e = Explain.why_not(graph(), @seed, "https://b.example/dormant")
      assert e.reason == :inactive
    end

    test "reports :already_followed" do
      e = Explain.why_not(graph(), @seed, "https://b.example/ok")
      assert e.reason == :already_followed
    end

    test "reports :language_mismatch" do
      e = Explain.why_not(graph(), @seed, "https://b.example/english", langs: ["ca"])
      assert e.reason == :language_mismatch
    end

    test "reports :subject_mismatch" do
      e = Explain.why_not(graph(), @seed, "https://b.example/music", subjects: ["rust"])
      assert e.reason == :subject_mismatch
    end

    test "reports nil for an actor that would be suggested" do
      e = Explain.why_not(graph(), @seed, "https://b.example/music")
      assert e.reason == nil
      assert e.suggested?
    end
  end

  describe "reason ordering" do
    test "self wins over everything" do
      e = Explain.why_not(graph(), @seed, @seed, exclude: [@seed], langs: ["en"])
      assert e.reason == :self
    end

    test "exclusion wins over graph state" do
      e =
        Explain.why_not(graph(), @seed, "https://b.example/opted_out",
          exclude: ["https://b.example/opted_out"]
        )

      assert e.reason == :excluded
    end

    test "opted_out wins over already_followed" do
      g =
        graph()
        |> Graph.add_edge(@seed, "https://b.example/opted_out", :social)

      assert Explain.why_not(g, @seed, "https://b.example/opted_out").reason == :opted_out
    end

    test "already_followed wins over language mismatch" do
      assert Explain.why_not(graph(), @seed, "https://b.example/ok", langs: ["en"]).reason ==
               :already_followed
    end
  end

  describe "walk-dependent reasons" do
    test "reports :not_reachable when the actor is absent from the candidates" do
      candidates = [{"https://b.example/ok", 0.5}]

      e =
        Explain.why_not(graph(), @seed, "https://b.example/music", candidates: candidates)

      assert e.reason == :not_reachable
    end

    test "reports :below_cutoff when reachable but outside the limit" do
      candidates = [{"https://b.example/ok", 0.9}, {"https://b.example/music", 0.1}]

      e =
        Explain.why_not(graph(), @seed, "https://b.example/music",
          candidates: candidates,
          limit: 1
        )

      assert e.reason == :below_cutoff
    end

    test "a candidate within the limit is suggested" do
      candidates = [{"https://b.example/music", 0.5}]

      e = Explain.why_not(graph(), @seed, "https://b.example/music", candidates: candidates)
      assert e.reason == nil
    end
  end

  describe "messages" do
    test "every reason has a human-readable message" do
      reasons = [
        :self,
        :excluded,
        :unknown_actor,
        :opted_out,
        :not_discoverable,
        :inactive,
        :already_followed,
        :language_mismatch,
        :subject_mismatch,
        :not_reachable,
        :below_cutoff
      ]

      for reason <- reasons do
        e = explain_for(reason)
        assert is_binary(e.message)
        assert e.message != ""
      end
    end

    test "the suggested case says so" do
      e = Explain.why_not(graph(), @seed, "https://b.example/music")
      assert e.message =~ "in your suggestions"
    end
  end

  describe "why_not_many/4" do
    test "preserves order" do
      actors = ["https://b.example/ok", "https://b.example/music", @seed]
      results = Explain.why_not_many(graph(), @seed, actors)

      assert Enum.map(results, & &1.actor) == actors
    end

    test "handles an empty list" do
      assert Explain.why_not_many(graph(), @seed, []) == []
    end
  end

  # Build the minimal graph that produces each reason.
  defp explain_for(:self), do: Explain.why_not(graph(), @seed, @seed)

  defp explain_for(:excluded),
    do: Explain.why_not(graph(), @seed, "https://b.example/ok", exclude: ["https://b.example/ok"])

  defp explain_for(:unknown_actor), do: Explain.why_not(graph(), @seed, "https://nope.example/x")
  defp explain_for(:opted_out), do: Explain.why_not(graph(), @seed, "https://b.example/opted_out")

  defp explain_for(:not_discoverable),
    do: Explain.why_not(graph(), @seed, "https://b.example/hidden")

  defp explain_for(:inactive), do: Explain.why_not(graph(), @seed, "https://b.example/dormant")
  defp explain_for(:already_followed), do: Explain.why_not(graph(), @seed, "https://b.example/ok")

  defp explain_for(:language_mismatch),
    do: Explain.why_not(graph(), @seed, "https://b.example/english", langs: ["ca"])

  defp explain_for(:subject_mismatch),
    do: Explain.why_not(graph(), @seed, "https://b.example/music", subjects: ["rust"])

  defp explain_for(:not_reachable),
    do: Explain.why_not(graph(), @seed, "https://b.example/music", candidates: [])

  defp explain_for(:below_cutoff),
    do:
      Explain.why_not(graph(), @seed, "https://b.example/music",
        candidates: [{"https://b.example/ok", 1.0}, {"https://b.example/music", 0.1}],
        limit: 1
      )
end
