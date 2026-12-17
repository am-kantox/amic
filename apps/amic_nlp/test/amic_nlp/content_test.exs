defmodule AmicNlp.ContentTest do
  use ExUnit.Case, async: true

  alias AmicNlp.{Content, Language, Topic}

  describe "extract_terms/1" do
    test "extracts curated topics, hashtags, and salient multilingual keywords" do
      terms =
        Content.extract_terms(
          "<p>Deploying #kubernetes clusters with Elixir OTP and #distributed systems</p>"
        )

      assert "elixir" in terms
      assert "#kubernetes" in terms
      assert "#distributed" in terms
      assert "kubernetes" in terms
      assert "clusters" in terms
    end

    test "supports Russian text and detects ru language" do
      ru = "Мы сегодня обсуждаем программирование и распределённые системы на #эликсир"
      assert {:ok, "ru", _conf} = Language.detect(ru)

      terms = Content.extract_terms(ru)
      assert "#эликсир" in terms
      assert "программирование" in terms
    end
  end

  describe "build_profile/2" do
    test "caps analysis to 100 latest posts and filters one-off noise terms" do
      now = ~U[2026-12-17 12:00:00Z]

      posts =
        for i <- 1..120 do
          %{
            topics: ["#beam", "kubernetes", "noiseword#{i}"],
            published_at: DateTime.add(now, -i * 3600, :second)
          }
        end

      vec = Content.build_profile(posts, max_posts: 100, now: now)

      assert Map.has_key?(vec, "#beam")
      assert Map.has_key?(vec, "kubernetes")
      refute Map.has_key?(vec, "noiseword1")
      refute Map.has_key?(vec, "noiseword115")

      # Vector is L2-normalised.
      norm = :math.sqrt(Enum.reduce(vec, 0.0, fn {_k, w}, acc -> acc + w * w end))
      assert_in_delta norm, 1.0, 1.0e-6
    end

    test "produces high cosine similarity for two actors sharing toot content" do
      posts_a =
        for _ <- 1..6,
            do: %{
              topics: Content.extract_terms("Building #kubernetes operators in Go and #devops")
            }

      posts_b =
        for _ <- 1..6,
            do: %{
              topics: Content.extract_terms("Managing #kubernetes clusters with #devops tools")
            }

      vec_a = Content.build_profile(posts_a)
      vec_b = Content.build_profile(posts_b)

      assert Topic.similarity(vec_a, vec_b) > 0.5
    end
  end
end
