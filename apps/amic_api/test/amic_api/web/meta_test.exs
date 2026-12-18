defmodule AmicApi.Web.MetaTest do
  @moduledoc """
  Tests for the Open Graph / Twitter card metadata.

  The tags are read by crawlers that cannot execute JavaScript and cannot
  resolve relative URLs, so the things worth asserting are: the tags are
  present, the URLs are absolute, and the image dimensions match the asset that
  is actually served.
  """
  use ExUnit.Case, async: false

  alias AmicApi.Web.Meta

  setup do
    original = Application.get_env(:amic_api, :aggregator_id)
    on_exit(fn -> restore(:aggregator_id, original) end)
    :ok
  end

  defp restore(key, nil), do: Application.delete_env(:amic_api, key)
  defp restore(key, value), do: Application.put_env(:amic_api, key, value)

  describe "tags/3" do
    test "emits the Open Graph basics" do
      tags = Meta.tags("Amic — federated subscription suggestions", "/")

      assert tags =~ ~S(<meta property="og:title")
      assert tags =~ ~S(<meta property="og:description")
      assert tags =~ ~S(<meta property="og:type" content="website")
      assert tags =~ ~S(<meta property="og:url")
      assert tags =~ ~S(<meta property="og:site_name" content="Amic")
    end

    test "emits the Twitter card basics" do
      tags = Meta.tags("Amic", "/")

      assert tags =~ ~S(<meta name="twitter:card" content="summary_large_image")
      assert tags =~ ~S(<meta name="twitter:title")
      assert tags =~ ~S(<meta name="twitter:description")
      assert tags =~ ~S(<meta name="twitter:image")
    end

    test "emits a plain description meta tag" do
      assert Meta.tags("Amic", "/") =~ ~S(<meta name="description")
    end

    test "points og:image at the landscape card" do
      tags = Meta.tags("Amic", "/")

      assert tags =~ "/static/og-card.png"
      refute tags =~ "/static/og-square.png"
    end

    test "declares image dimensions matching the generated card" do
      tags = Meta.tags("Amic", "/")

      assert tags =~ ~S(<meta property="og:image:width" content="1200")
      assert tags =~ ~S(<meta property="og:image:height" content="630")
    end

    test "resolves og:url and og:image to absolute URLs" do
      Application.put_env(:amic_api, :aggregator_id, "https://amic.example/actor")

      tags = Meta.tags("Amic", "/login")

      assert tags =~ ~S(content="https://amic.example/login")
      assert tags =~ ~S(content="https://amic.example/static/og-card.png")
    end

    test "uses the configured origin rather than a hardcoded host" do
      Application.put_env(:amic_api, :aggregator_id, "https://amic.oeditus.com/actor")

      tags = Meta.tags("Amic", "/")

      assert tags =~ "https://amic.oeditus.com/static/og-card.png"
      refute tags =~ "amic.example"
    end

    test "carries a non-empty default description" do
      tags = Meta.tags("Amic", "/")
      description = Meta.default_description()

      assert String.length(description) > 20
      assert tags =~ description
    end

    test "accepts a per-page description" do
      tags = Meta.tags("Sign in", "/login", description: "Sign in to Amic.")

      assert tags =~ ~S(content="Sign in to Amic.")
    end

    test "escapes quotes and angle brackets in the description" do
      tags = Meta.tags("Amic", "/", description: ~s(A "quoted" <value> & more))

      assert tags =~ "&quot;quoted&quot;"
      assert tags =~ "&lt;value&gt;"
      assert tags =~ "&amp;"
      refute tags =~ ~s(<value>)
    end

    test "escapes the title" do
      tags = Meta.tags(~s(Amic "quoted"), "/")

      assert tags =~ "&quot;quoted&quot;"
    end
  end

  describe "square_tags/3" do
    test "uses Twitter's square summary card" do
      tags = Meta.square_tags("Amic", "/")

      assert tags =~ ~S(<meta name="twitter:card" content="summary")
      assert tags =~ "/static/og-square.png"
    end

    test "declares square dimensions" do
      tags = Meta.square_tags("Amic", "/")

      assert tags =~ ~S(<meta name="twitter:image:width" content="400")
      assert tags =~ ~S(<meta name="twitter:image:height" content="400")
    end
  end

  describe "public_origin/0" do
    test "strips the actor path from the aggregator id" do
      Application.put_env(:amic_api, :aggregator_id, "https://amic.oeditus.com/actor")

      assert Meta.public_origin() == "https://amic.oeditus.com"
    end

    test "keeps a non-default port" do
      Application.put_env(:amic_api, :aggregator_id, "http://localhost:4000/actor")

      assert Meta.public_origin() == "http://localhost:4000"
    end

    test "drops the default https port" do
      Application.put_env(:amic_api, :aggregator_id, "https://amic.oeditus.com:443/actor")

      assert Meta.public_origin() == "https://amic.oeditus.com"
    end

    test "falls back to a placeholder origin when nothing is configured" do
      Application.delete_env(:amic_api, :aggregator_id)

      assert Meta.public_origin() == "https://amic.example"
    end

    test "falls back when the configured value is not a URL" do
      Application.put_env(:amic_api, :aggregator_id, "not-a-url")

      assert Meta.public_origin() == "https://amic.example"
    end
  end

  describe "the card assets" do
    test "exist in the static directory" do
      static = Application.app_dir(:amic_api, "priv/static")

      assert File.exists?(Path.join(static, "og-card.png"))
      assert File.exists?(Path.join(static, "og-square.png"))
    end

    test "the landscape card is 1200x630" do
      static = Application.app_dir(:amic_api, "priv/static")

      assert png_dimensions(Path.join(static, "og-card.png")) == {1200, 630}
    end

    test "the square card is 400x400" do
      static = Application.app_dir(:amic_api, "priv/static")

      assert png_dimensions(Path.join(static, "og-square.png")) == {400, 400}
    end

    test "the cards are small enough for a social crawler to fetch" do
      static = Application.app_dir(:amic_api, "priv/static")

      for name <- ~w(og-card.png og-square.png) do
        size = File.stat!(Path.join(static, name)).size
        assert size < 300_000, "#{name} is #{size} bytes, too large for a preview card"
      end
    end
  end

  # Read width/height straight out of the IHDR chunk: the first 8 bytes of the
  # chunk payload after the 8-byte signature and the 8-byte length/type header.
  defp png_dimensions(path) do
    <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _len::32, "IHDR", width::32, height::32,
      _rest::binary>> = File.read!(path)

    {width, height}
  end
end
