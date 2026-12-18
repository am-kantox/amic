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

    test "preserves Mastodon HTML hashtag anchors and merges metadata hashtags" do
      html =
        ~s(<p>Building with <a href="https://mastodon.social/tags/elixir" class="mention hashtag" rel="tag">#<span>ElixirLang</span></a> and <a href="https://mastodon.social/@bob" class="u-url mention">@<span>bob</span></a></p>)

      assert Content.clean_text(html) == "Building with #ElixirLang and"
      assert Content.extract_hashtags(html) == ["#elixirlang"]

      terms = Content.extract_terms(html, hashtags: ["#BEAM", "#elixirlang"])
      assert "#elixirlang" in terms
      assert "#beam" in terms
      refute "bob" in terms
    end
  end

  describe "top_hashtags/2" do
    test "returns top 5 hashtags as-is ranked by post frequency" do
      posts = [
        %{
          text:
            ~s(<p>Post 1 <a class="mention hashtag" rel="tag">#<span>Elixir</span></a> #Linux #BEAM</p>),
          hashtags: ["#Elixir", "#Linux"]
        },
        %{
          text: "<p>Post 2 #Elixir #Linux #Rust #OTP</p>"
        },
        %{
          text: "<p>Post 3 #elixir #Linux #Photography #Fediverse</p>"
        },
        %{
          text: "<p>Post 4 #Elixir #Photography #Fediverse #ExtraTag</p>",
          hashtags: ["#MetaOnly"]
        },
        %{
          text: "<p>Post 5 #Elixir #Photography</p>"
        }
      ]

      # Counts:
      # #Elixir: 5 (4x #Elixir, 1x #elixir -> #Elixir)
      # #Linux: 3
      # #Photography: 3
      # #Fediverse: 2
      # #BEAM: 1, #ExtraTag: 1, #MetaOnly: 1, #OTP: 1, #Rust: 1 (tie-break alphabetical -> #BEAM)
      assert Content.top_hashtags(posts, 5) == [
               "#Elixir",
               "#Linux",
               "#Photography",
               "#Fediverse",
               "#BEAM"
             ]
    end

    test "deduplicates HTML and metadata hashtags within the same post" do
      posts = [
        %{
          text: ~s(<p><a class="mention hashtag" rel="tag">#<span>Elixir</span></a> #Elixir</p>),
          hashtags: ["#elixir"]
        },
        %{text: "<p>#Rust</p>"},
        %{text: "<p>#Rust</p>"}
      ]

      assert Content.top_hashtags(posts, 5) == ["#Rust", "#Elixir"]
    end

    test "returns empty list when posts have no hashtags" do
      assert Content.top_hashtags([%{text: "<p>Just plain text.</p>"}]) == []
    end
  end

  describe "clean_excerpt/2" do
    test "builds a mention-free, URL-free bullet digest" do
      posts = [
        %{
          text:
            ~S(<p><span class="h-card"><a class="u-url mention">@<span>dmitry84</span></a></span> Shipping a new Rust compiler pass https://rust-lang.org</p>)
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

  describe "clean_excerpt_by_lang/2" do
    test "splits posts into one excerpt per language, dominant first" do
      posts =
        for i <- 1..4 do
          %{text: "Deploying Elixir services on Linux today, part #{i}.", langs: ["en"]}
        end ++
          for i <- 1..3 do
            %{text: "Разворачиваю сервисы на Elixir и Linux сегодня, часть #{i}.", langs: ["ru"]}
          end

      groups = Content.clean_excerpt_by_lang(posts)

      assert Enum.sort(Map.keys(groups)) == ["en", "ru"]
      assert groups["en"] =~ "Deploying Elixir services on Linux"
      assert groups["ru"] =~ "Разворачиваю сервисы"
    end

    test "drops language groups below the minimum post count" do
      en_posts =
        for i <- 1..4 do
          %{text: "Deploying Elixir services on Linux today, part #{i}.", langs: ["en"]}
        end

      posts = [%{text: "Un seul post en français sur Elixir et Linux.", langs: ["fr"]} | en_posts]

      groups = Content.clean_excerpt_by_lang(posts)

      assert Map.keys(groups) == ["en"]
      refute Map.has_key?(groups, "fr")
    end

    test "falls back to detection when a post carries no language tag" do
      posts =
        for i <- 1..3 do
          %{text: "Deploying Elixir services on Linux today, part #{i}."}
        end

      groups = Content.clean_excerpt_by_lang(posts)

      assert Map.keys(groups) == ["en"]
    end

    test "returns an empty map when no group reaches the minimum" do
      posts = [%{text: "Deploying Elixir services on Linux today.", langs: ["en"]}]

      assert Content.clean_excerpt_by_lang(posts) == %{}
    end

    test "strips mentions and URLs from every group" do
      posts =
        for i <- 1..3 do
          %{
            text:
              ~s(<p><span class="h-card"><a class="u-url mention">@<span>dmitry84</span></a></span> Shipping a new Rust compiler pass https://rust-lang.org #{i}</p>),
            langs: ["en"]
          }
        end

      excerpt = Content.clean_excerpt_by_lang(posts)["en"]

      assert excerpt =~ "Shipping a new Rust compiler pass"
      refute excerpt =~ "dmitry84"
      refute excerpt =~ "https://"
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
