defmodule AmicNlp.TopicTest do
  use ExUnit.Case, async: true

  alias AmicNlp.Topic

  describe "extract/1" do
    test "detects a single topic" do
      vec = Topic.extract("I love writing rust and cargo makes builds easy")
      assert Map.has_key?(vec, "rust")
      assert map_size(vec) == 1
    end

    test "detects multiple topics" do
      vec = Topic.extract("cooking pasta while listening to music on guitar")
      assert Map.has_key?(vec, "cooking")
      assert Map.has_key?(vec, "music")
    end

    test "returns an empty map for unrelated text" do
      assert Topic.extract("zxcv qwer asdf") == %{}
    end

    test "returns an empty map for empty text" do
      assert Topic.extract("") == %{}
    end

    test "returns an empty map for non-binary input" do
      assert Topic.extract(nil) == %{}
    end

    test "normalises the vector to unit L2 norm" do
      vec = Topic.extract("rust cargo crates elixir phoenix music album")
      norm = :math.sqrt(Enum.reduce(vec, 0.0, fn {_t, w}, acc -> acc + w * w end))
      assert_in_delta norm, 1.0, 1.0e-9
    end

    test "is deterministic" do
      text = "rust cargo elixir phoenix music album cooking recipe"
      assert Topic.extract(text) == Topic.extract(text)
    end

    test "damps repeated terms so one word cannot dominate" do
      once = Topic.extract("rust")
      many = Topic.extract("rust rust rust rust rust rust rust rust")

      # Both are single-topic, so both normalise to 1.0; the damping shows up
      # when a second topic is present.
      assert_in_delta once["rust"], 1.0, 1.0e-9
      assert_in_delta many["rust"], 1.0, 1.0e-9

      mixed = Topic.extract("rust rust rust rust rust cargo music")
      assert mixed["rust"] > mixed["music"]
    end

    test "ignores stoplist words" do
      assert Topic.extract("the and for with this that") == %{}
    end

    test "matches hashtags after sigil stripping" do
      assert Map.has_key?(Topic.extract("#rust is great"), "rust")
    end

    test "ignores URLs" do
      assert Topic.extract("https://example.com/rust") == %{}
    end
  end

  describe "merge/1" do
    test "combines vectors" do
      a = Topic.extract("rust cargo")
      b = Topic.extract("music album")
      merged = Topic.merge([a, b])

      assert Map.has_key?(merged, "rust")
      assert Map.has_key?(merged, "music")
    end

    test "returns an empty map for an empty list" do
      assert Topic.merge([]) == %{}
    end

    test "re-normalises the result" do
      a = Topic.extract("rust cargo")
      b = Topic.extract("music album")
      merged = Topic.merge([a, b])

      norm = :math.sqrt(Enum.reduce(merged, 0.0, fn {_t, w}, acc -> acc + w * w end))
      assert_in_delta norm, 1.0, 1.0e-9
    end

    test "accumulates weight for repeated topics" do
      a = Topic.extract("rust")
      b = Topic.extract("rust")
      merged = Topic.merge([a, b])

      assert_in_delta merged["rust"], 1.0, 1.0e-9
    end
  end

  describe "similarity/2" do
    test "identical vectors are 1.0" do
      vec = Topic.extract("rust cargo")
      assert_in_delta Topic.similarity(vec, vec), 1.0, 1.0e-9
    end

    test "disjoint vectors are 0.0" do
      a = Topic.extract("rust cargo")
      b = Topic.extract("music album")
      assert_in_delta Topic.similarity(a, b), 0.0, 1.0e-9
    end

    test "empty vectors are 0.0" do
      assert Topic.similarity(%{}, Topic.extract("rust")) == 0.0
      assert Topic.similarity(%{}, %{}) == 0.0
    end

    test "partial overlap is between 0 and 1" do
      a = Topic.extract("rust cargo music")
      b = Topic.extract("rust cargo cooking")
      sim = Topic.similarity(a, b)

      assert sim > 0.0
      assert sim < 1.0
    end

    test "is symmetric" do
      a = Topic.extract("rust music")
      b = Topic.extract("rust cooking")
      assert_in_delta Topic.similarity(a, b), Topic.similarity(b, a), 1.0e-9
    end
  end

  describe "topics/0 and terms/1" do
    test "lists known topics" do
      topics = Topic.topics()
      assert "rust" in topics
      assert "music" in topics
      assert topics == Enum.sort(topics)
    end

    test "returns terms for a topic" do
      assert "cargo" in Topic.terms("rust")
    end

    test "returns an empty list for an unknown topic" do
      assert Topic.terms("nonsense") == []
    end
  end
end
