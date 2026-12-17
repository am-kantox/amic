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
      assert "software" in terms
      assert "программирование" in terms
    end

    test "strips Mastodon mentions, URLs, digit handles, and Russian conversational stopwords" do
      html = """
      <p><span class="h-card"><a href="https://mastodon.social/@dmitry84" class="u-url mention">@<span>dmitry84</span></a></span>
      @johan В итоге случайно идёт сделать что-то про Linux и Rust https://example.org/foo</p>
      """

      terms = Content.extract_terms(html)

      assert "linux" in terms
      assert "rust" in terms
      refute "dmitry84" in terms
      refute "johan" in terms
      refute "идёт" in terms
      refute "итоге" in terms
      refute "сделать" in terms
      refute "случайно" in terms
      refute "example" in terms
    end
  end

  describe "clean_excerpt/2" do
    test "builds a mention-free, URL-free bullet digest" do
      posts = [
        %{
          text:
            ~s(<p><span class="h-card"><a class="u-url mention">@<span>dmitry84</span></a></span> Shipping a new Rust compiler pass https://rust-lang.org</p>)
        },
        %{text: "Short"}
      ]

      excerpt = Content.clean_excerpt(posts)
      assert excerpt =~ "Shipping a new Rust compiler pass"
      refute excerpt =~ "dmitry84"
      refute excerpt =~ "https://"
      refute excerpt =~ "Short"
    end
  end

  describe "build_profile/2" do
    test "downweights overly generic corpus terms and cleans stale noisy post terms" do
      posts =
        for _ <- 1..6 do
          %{topics: ["dmitry84", "идёт", "сделать", "genericword", "nixos", "linux"]}
        end

      vec =
        Content.build_profile(posts,
          corpus_df: %{"genericword" => 80, "nixos" => 2},
          corpus_size: 100
        )

      refute Map.has_key?(vec, "dmitry84")
      refute Map.has_key?(vec, "идёт")
      refute Map.has_key?(vec, "сделать")
      assert vec["linux"] > vec["genericword"]
      assert vec["nixos"] > vec["genericword"]
    end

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
