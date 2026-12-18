defmodule AmicApi.Web.Meta do
  @moduledoc """
  Open Graph and Twitter card metadata, shared by every server-rendered page.

  ## Why one module

  The tags are pure data derived from three inputs — a title, a description, and
  the page path — so the pages that emit them should not each re-derive the
  absolute URLs. `tags/3` is the single place that knows how a public origin is
  resolved and which image the cards point at.

  ## The public origin

  Social crawlers fetch `og:image` over the public internet, so the value must be
  an absolute URL. It is derived from the configured `aggregator_id`
  (`https://amic.oeditus.com/actor` → `https://amic.oeditus.com`) because that is
  the one host the deployment is already required to declare. When it is unset —
  a dev box, a test — it falls back to the request's own scheme and host, which
  is the best available answer and keeps the tags well-formed rather than absent.

  ## The images

  `og-card.png` (1200×630) is the landscape card social platforms expect;
  `og-square.png` (400×400) feeds Twitter's `summary` card, which is square.
  Both are generated from `priv/static/images/logo.png` by
  `scripts/make_og_image.py` and served from `/static`.
  """

  @card_image "/static/og-card.png"
  @square_image "/static/og-square.png"
  @card_width 1200
  @card_height 630
  @square_width 400
  @square_height 400

  @site_name "Amic"

  @doc """
  The default description used when a page has nothing more specific to say.
  """
  @spec default_description() :: String.t()
  def default_description do
    "Amic monitors the Fediverse, builds a graph of people connected by " <>
      "subscriptions and shared subjects, and answers: who should this person " <>
      "subscribe to next, and why?"
  end

  @doc """
  Render the Open Graph and Twitter card `<meta>` tags.

  `title` is the page title without the site suffix — the caller's `<title>`
  already carries that. `path` is the page's path (`"/"`, `"/login"`, …) and is
  resolved against the public origin to form `og:url`.

  `opts` accepts `:description` (defaults to `default_description/0`) and
  `:type` (defaults to `"website"`).
  """
  @spec tags(String.t(), String.t(), keyword()) :: String.t()
  def tags(title, path, opts \\ []) do
    description = Keyword.get(opts, :description, default_description())
    type = Keyword.get(opts, :type, "website")

    origin = public_origin()
    url = origin <> path
    card_image = origin <> @card_image

    """
    <meta name="description" content="#{escape(description)}">
    <meta property="og:site_name" content="#{escape(@site_name)}">
    <meta property="og:type" content="#{escape(type)}">
    <meta property="og:title" content="#{escape(title)}">
    <meta property="og:description" content="#{escape(description)}">
    <meta property="og:url" content="#{escape(url)}">
    <meta property="og:image" content="#{escape(card_image)}">
    <meta property="og:image:type" content="image/png">
    <meta property="og:image:width" content="#{@card_width}">
    <meta property="og:image:height" content="#{@card_height}">
    <meta property="og:image:alt" content="#{escape(alt_text())}">
    <meta name="twitter:card" content="summary_large_image">
    <meta name="twitter:title" content="#{escape(title)}">
    <meta name="twitter:description" content="#{escape(description)}">
    <meta name="twitter:image" content="#{escape(card_image)}">
    <meta name="twitter:image:alt" content="#{escape(alt_text())}">
    <meta name="twitter:image:width" content="#{@card_width}">
    <meta name="twitter:image:height" content="#{@card_height}">
    """
  end

  @doc """
  The square variant, for pages that would rather use Twitter's `summary` card.

  Not used by default — `tags/3` already emits the large-image card, which is
  the better default for a site with a landscape card. Kept here so the square
  asset has a documented entry point rather than being an orphaned file.
  """
  @spec square_tags(String.t(), String.t(), keyword()) :: String.t()
  def square_tags(title, path, opts \\ []) do
    description = Keyword.get(opts, :description, default_description())
    origin = public_origin()

    """
    <meta name="twitter:card" content="summary">
    <meta name="twitter:title" content="#{escape(title)}">
    <meta name="twitter:description" content="#{escape(description)}">
    <meta name="twitter:image" content="#{escape(origin <> @square_image)}">
    <meta name="twitter:image:alt" content="#{escape(alt_text())}">
    <meta name="twitter:image:width" content="#{@square_width}">
    <meta name="twitter:image:height" content="#{@square_height}">
    <meta property="og:url" content="#{escape(origin <> path)}">
    """
  end

  @doc """
  The absolute public origin, without a trailing slash.

  Read from `:aggregator_id` — `https://amic.oeditus.com/actor` yields
  `https://amic.oeditus.com`. Falls back to `https://amic.example` when nothing
  is configured, so the tags stay absolute and well-formed in a bare dev shell.
  """
  @spec public_origin() :: String.t()
  def public_origin do
    id = Application.get_env(:amic_api, :aggregator_id, "https://amic.example/actor")

    case URI.parse(id) do
      %URI{scheme: scheme, host: host, port: port}
      when is_binary(scheme) and is_binary(host) and host != "" ->
        default_port = if scheme == "https", do: 443, else: 80

        if port && port != default_port do
          "#{scheme}://#{host}:#{port}"
        else
          "#{scheme}://#{host}"
        end

      _ ->
        "https://amic.example"
    end
  end

  defp alt_text do
    "The Amic logo: a blue mark on a dark background"
  end

  defp escape(str) do
    str
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end
end
