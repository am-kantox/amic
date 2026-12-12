defmodule AmicNlp.ProfileTest do
  use ExUnit.Case, async: true

  alias AmicNlp.Profile

  describe "build/2" do
    test "builds a topic profile from posts" do
      posts = [
        %{text: "Writing rust and cargo today, the borrow checker is kind"},
        %{text: "More rust, more crates, building with cargo"}
      ]

      profile = Profile.build(posts)

      assert Map.has_key?(profile.topics, "rust")
      assert profile.post_count == 2
    end

    test "merges topics across posts" do
      posts = [
        %{text: "rust cargo"},
        %{text: "music album guitar"}
      ]

      profile = Profile.build(posts)
      assert Map.has_key?(profile.topics, "rust")
      assert Map.has_key?(profile.topics, "music")
    end

    test "normalises the merged vector" do
      posts = [%{text: "rust cargo"}, %{text: "music album"}]
      profile = Profile.build(posts)

      norm = :math.sqrt(Enum.reduce(profile.topics, 0.0, fn {_t, w}, acc -> acc + w * w end))
      assert_in_delta norm, 1.0, 1.0e-9
    end

    test "collects languages" do
      posts = [
        %{text: "The cat is on the mat and it was not happy with that"},
        %{text: "The dog is in the house and it was not happy with that"}
      ]

      profile = Profile.build(posts)
      assert "en" in profile.langs
    end

    test "returns an empty profile for no posts" do
      profile = Profile.build([])
      assert profile.topics == %{}
      assert profile.langs == []
      assert profile.post_count == 0
    end

    test "skips posts with no recognisable topics" do
      posts = [%{text: "zxcv qwer"}, %{text: "rust cargo"}]
      profile = Profile.build(posts)

      assert Map.has_key?(profile.topics, "rust")
      assert profile.post_count == 2
    end

    test "handles posts missing a text key" do
      profile = Profile.build([%{}])
      assert profile.topics == %{}
    end

    test "weights posts equally regardless of length" do
      short = [%{text: "rust"}]
      long = [%{text: "rust " <> String.duplicate("cargo crates ", 50)}]

      short_profile = Profile.build(short)
      long_profile = Profile.build(long)

      # Both single-topic, so both normalise to the same unit vector.
      assert_in_delta short_profile.topics["rust"], long_profile.topics["rust"], 1.0e-9
    end
  end

  describe "recency weighting" do
    test "older posts contribute less" do
      now = ~U[2026-12-12 00:00:00Z]

      posts = [
        %{text: "rust cargo", published_at: now},
        %{text: "music album", published_at: DateTime.add(now, -365, :day)}
      ]

      profile = Profile.build(posts, recency_half_life_days: 30, now: now)

      assert profile.topics["rust"] > profile.topics["music"]
    end

    test "without recency weighting both topics weigh the same" do
      now = ~U[2026-12-12 00:00:00Z]

      posts = [
        %{text: "rust cargo", published_at: now},
        %{text: "music album", published_at: DateTime.add(now, -365, :day)}
      ]

      profile = Profile.build(posts, now: now)
      assert_in_delta profile.topics["rust"], profile.topics["music"], 1.0e-9
    end

    test "posts without a timestamp are not penalised" do
      now = ~U[2026-12-12 00:00:00Z]
      posts = [%{text: "rust cargo"}, %{text: "music album"}]

      profile = Profile.build(posts, recency_half_life_days: 30, now: now)
      assert_in_delta profile.topics["rust"], profile.topics["music"], 1.0e-9
    end
  end

  describe "language confidence filtering" do
    test "drops posts below the confidence threshold" do
      posts = [
        %{text: "The cat is on the mat and it was not happy with that"},
        %{text: "zxcv qwer"}
      ]

      profile = Profile.build(posts, min_lang_confidence: 0.5)
      assert "en" in profile.langs
    end
  end
end
