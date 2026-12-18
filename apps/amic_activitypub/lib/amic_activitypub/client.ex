defmodule AmicActivitypub.Client do
  @moduledoc """
  Minimal ActivityPub client: fetches actor documents and collections.

  Phase 1 scope is deliberately narrow — enough to walk a following graph to
  depth 2. It does **not** parse posts yet (that is Phase 2, with the semantic
  layer).

  ## Signing

  Requests are signed with HTTP Signatures when a private key is configured.
  Unsigned requests are `403` from most instances, so signing is the default
  path rather than an option.

  ## Politeness

  This module does **not** rate limit. Rate limiting belongs to
  `AmicCrawl.RateLimiter`, one bucket per host, so that politeness is enforced
  at the point where concurrency is decided rather than buried in the HTTP
  layer.
  """

  alias AmicActivitypub.Signature

  @type actor_doc :: %{
          id: String.t(),
          preferred_username: String.t() | nil,
          name: String.t() | nil,
          inbox: String.t() | nil,
          outbox: String.t() | nil,
          following: String.t() | nil,
          followers: String.t() | nil,
          public_key_pem: String.t() | nil,
          public_key_owner: String.t() | nil,
          discoverable: boolean(),
          indexable: boolean(),
          opted_out: boolean(),
          langs: [String.t()]
        }

  @doc """
  Fetch and normalise an actor document.

  Accepts either a bare actor URL or a URL with a fragment/query.
  """
  @spec fetch_actor(String.t(), keyword()) :: {:ok, actor_doc()} | {:error, term()}
  def fetch_actor(url, opts \\ []) do
    with {:ok, body} <- get_json(url, opts) do
      {:ok, normalise_actor(body)}
    end
  end

  @doc """
  Resolve a Fediverse handle (`user` on `host`) to its canonical ActivityPub
  actor URL via WebFinger (`/.well-known/webfinger`).

  Returns `{:ok, href}` when a safe `rel="self"` ActivityPub link is found, or
  `{:error, reason}` otherwise.
  """
  @spec resolve_webfinger(String.t(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def resolve_webfinger(host, username, opts \\ [])
      when is_binary(host) and is_binary(username) do
    resource = URI.encode_www_form("acct:#{username}@#{host}")
    url = "https://#{host}/.well-known/webfinger?resource=#{resource}"

    with {:ok, %{"links" => links}} when is_list(links) <- get_json(url, opts),
         href when is_binary(href) <- find_self_ap_link(links),
         true <- safe_url?(href) do
      {:ok, href}
    else
      {:error, reason} -> {:error, reason}
      false -> {:error, :unsafe_url}
      _ -> {:error, :webfinger_not_found}
    end
  end

  defp find_self_ap_link(links) do
    links
    |> Enum.find(fn link ->
      is_map(link) and
        link["rel"] == "self" and
        is_binary(link["href"]) and
        ap_link_type?(link["type"])
    end)
    |> case do
      %{"href" => href} -> href
      _ -> nil
    end
  end

  defp ap_link_type?(type) when is_binary(type) do
    down = String.downcase(type)

    String.starts_with?(down, "application/activity+json") or
      String.starts_with?(down, "application/ld+json")
  end

  defp ap_link_type?(_), do: false

  @public_collections [
    "https://www.w3.org/ns/activitystreams#Public",
    "as:Public",
    "Public"
  ]

  @doc """
  Fetch an ordered collection and return the item URLs.

  Handles inline (`orderedItems` / `items`), paginated (`first` -> `next`), and
  embedded-`first` page shapes, stopping at `:max_pages` or when a page URL
  repeats.

  ## Options

    * `:max_pages` — cap on pages followed (default `5`)
    * `:before_page` — optional `(url -> :ok | {:error, reason})` gate called
      before fetching subsequent pages (used by the crawler for rate limiting,
      robots.txt, and budgets)
  """
  @spec fetch_collection(String.t(), keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def fetch_collection(url, opts \\ []) do
    max_pages = Keyword.get(opts, :max_pages, 5)
    do_fetch_collection(url, opts, max_pages, [], MapSet.new([url]))
  end

  defp do_fetch_collection(nil, _opts, _pages_left, acc, _seen), do: {:ok, Enum.reverse(acc)}
  defp do_fetch_collection(_url, _opts, 0, acc, _seen), do: {:ok, Enum.reverse(acc)}

  defp do_fetch_collection(url, opts, pages_left, acc, seen) do
    case get_json(url, opts) do
      {:ok, %{"orderedItems" => items} = page} when is_list(items) ->
        acc = prepend_ids(items, acc)
        follow_next(page["next"], opts, pages_left - 1, acc, seen)

      {:ok, %{"items" => items} = page} when is_list(items) ->
        acc = prepend_ids(items, acc)
        follow_next(page["next"], opts, pages_left - 1, acc, seen)

      {:ok, %{"first" => %{"orderedItems" => items} = first_page}} when is_list(items) ->
        acc = prepend_ids(items, acc)
        follow_next(first_page["next"], opts, pages_left - 1, acc, seen)

      {:ok, %{"first" => %{"items" => items} = first_page}} when is_list(items) ->
        acc = prepend_ids(items, acc)
        follow_next(first_page["next"], opts, pages_left - 1, acc, seen)

      {:ok, %{"first" => first}} ->
        follow_next(first, opts, pages_left - 1, acc, seen)

      {:ok, _other} ->
        {:ok, Enum.reverse(acc)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp prepend_ids(items, acc) do
    Enum.reduce(items, acc, fn item, inner ->
      case item_id(item) do
        <<_::utf8, _::binary>> = id -> [id | inner]
        _ -> inner
      end
    end)
  end

  defp follow_next(next_ref, opts, pages_left, acc, seen) do
    next_url = page_url(next_ref)

    if pages_left <= 0 or is_nil(next_url) or MapSet.member?(seen, next_url) do
      {:ok, Enum.reverse(acc)}
    else
      case maybe_gate_page(next_url, opts) do
        :ok ->
          do_fetch_collection(next_url, opts, pages_left, acc, MapSet.put(seen, next_url))

        {:error, :rate_limited} ->
          {:ok, Enum.reverse(acc)}

        {:error, _reason} ->
          {:ok, Enum.reverse(acc)}
      end
    end
  end

  defp maybe_gate_page(url, opts) do
    case Keyword.get(opts, :before_page) do
      fun when is_function(fun, 1) -> fun.(url)
      _ -> :ok
    end
  end

  @doc """
  Fetch publicly addressable posts from an actor's ActivityPub `outbox`.

  Per FEP-7e9f §Privacy and politeness, ONLY posts explicitly addressed to
  `as:Public` (`https://www.w3.org/ns/activitystreams#Public`) in `to` or `cc`
  are returned. Direct messages and followers-only posts are discarded.
  """
  @spec fetch_outbox(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def fetch_outbox(url, opts \\ []) do
    max_pages = Keyword.get(opts, :max_pages, 6)
    max_posts = Keyword.get(opts, :max_posts, 100)

    case do_fetch_outbox(
           url,
           Keyword.put(opts, :max_posts, max_posts),
           max_pages,
           [],
           MapSet.new([url])
         ) do
      {:ok, posts} -> {:ok, Enum.take(posts, max_posts)}
      error -> error
    end
  end

  defp do_fetch_outbox(nil, _opts, _pages_left, acc, _seen), do: {:ok, Enum.reverse(acc)}
  defp do_fetch_outbox(_url, _opts, 0, acc, _seen), do: {:ok, Enum.reverse(acc)}

  defp do_fetch_outbox(url, opts, pages_left, acc, seen) do
    case get_json(url, opts) do
      {:ok, %{"orderedItems" => items} = page} when is_list(items) ->
        acc = collect_public_posts(items, acc)
        follow_outbox_next(page["next"], opts, pages_left - 1, acc, seen)

      {:ok, %{"items" => items} = page} when is_list(items) ->
        acc = collect_public_posts(items, acc)
        follow_outbox_next(page["next"], opts, pages_left - 1, acc, seen)

      {:ok, %{"first" => %{"orderedItems" => items} = first_page}} when is_list(items) ->
        acc = collect_public_posts(items, acc)
        follow_outbox_next(first_page["next"], opts, pages_left - 1, acc, seen)

      {:ok, %{"first" => first}} ->
        follow_outbox_next(first, opts, pages_left - 1, acc, seen)

      {:ok, _other} ->
        {:ok, Enum.reverse(acc)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp follow_outbox_next(next_ref, opts, pages_left, acc, seen) do
    next_url = page_url(next_ref)
    max_posts = Keyword.get(opts, :max_posts, 100)

    if length(acc) >= max_posts or pages_left <= 0 or is_nil(next_url) or
         MapSet.member?(seen, next_url) do
      {:ok, Enum.reverse(acc)}
    else
      case maybe_gate_page(next_url, opts) do
        :ok ->
          do_fetch_outbox(next_url, opts, pages_left, acc, MapSet.put(seen, next_url))

        {:error, _reason} ->
          {:ok, Enum.reverse(acc)}
      end
    end
  end

  defp collect_public_posts(items, acc) do
    Enum.reduce(items, acc, fn item, inner ->
      case extract_public_post(item) do
        {:ok, post} -> [post | inner]
        :skip -> inner
      end
    end)
  end

  @doc """
  Check whether an ActivityPub object or activity is publicly addressable
  (`as:Public` in `to` or `cc`).
  """
  @spec public_addressing?(map()) :: boolean()
  def public_addressing?(%{} = obj) do
    recipients = List.wrap(obj["to"]) ++ List.wrap(obj["cc"])
    Enum.any?(recipients, &(&1 in @public_collections))
  end

  def public_addressing?(_), do: false

  defp extract_public_post(%{"type" => "Create", "object" => %{} = obj} = activity) do
    if public_addressing?(activity) or public_addressing?(obj) do
      extract_note(obj)
    else
      :skip
    end
  end

  defp extract_public_post(%{"type" => type} = obj) when type in ["Note", "Article"] do
    if public_addressing?(obj), do: extract_note(obj), else: :skip
  end

  defp extract_public_post(_), do: :skip

  defp extract_note(%{"id" => id, "content" => content} = obj)
       when is_binary(id) and is_binary(content) do
    published_at =
      with ts when is_binary(ts) <- obj["published"],
           {:ok, dt, _} <- DateTime.from_iso8601(ts) do
        DateTime.truncate(dt, :second)
      else
        _ -> nil
      end

    hashtags = extract_note_hashtags(obj["tag"])

    {:ok, %{ap_id: id, text: content, published_at: published_at, hashtags: hashtags}}
  end

  defp extract_note(_), do: :skip

  defp extract_note_hashtags(nil), do: []

  defp extract_note_hashtags(tags) do
    tags
    |> List.wrap()
    |> Enum.flat_map(fn
      %{"type" => "Hashtag", "name" => name} when is_binary(name) ->
        bare = name |> String.trim() |> String.trim_leading("#")

        if bare != "" and not Regex.match?(~r/^\d+$/u, bare) do
          ["#" <> bare]
        else
          []
        end

      _ ->
        []
    end)
    |> Enum.uniq_by(&String.downcase/1)
  end

  defp page_url(%{"id" => id}) when is_binary(id), do: id
  defp page_url(url) when is_binary(url), do: url
  defp page_url(_), do: nil

  defp item_id(%{"id" => id}) when is_binary(id), do: id
  defp item_id(url) when is_binary(url), do: url
  defp item_id(_), do: nil

  @doc """
  Normalise a raw ActivityPub actor document into Amic's shape.

  Unknown or missing fields degrade to `nil` rather than raising — instances in
  the wild omit plenty of optional properties.
  """
  @spec normalise_actor(map()) :: actor_doc()
  def normalise_actor(doc) do
    %{
      id: doc["id"],
      preferred_username: doc["preferredUsername"],
      name: doc["name"],
      inbox: doc["inbox"],
      outbox: collection_url(doc["outbox"]),
      following: collection_url(doc["following"]),
      followers: collection_url(doc["followers"]),
      public_key_pem: public_key_pem(doc["publicKey"]),
      public_key_owner: public_key_owner(doc["publicKey"]),
      discoverable: Map.get(doc, "discoverable", true) != false,
      indexable: Map.get(doc, "indexable", true) != false,
      opted_out: doc["amic:optedOut"] == true or doc["optedOut"] == true,
      langs: extract_langs(doc)
    }
  end

  defp collection_url(%{"id" => id}), do: id
  defp collection_url(url) when is_binary(url), do: url
  defp collection_url(_), do: nil

  defp public_key_pem(%{"publicKeyPem" => pem}) when is_binary(pem), do: pem
  defp public_key_pem([%{"publicKeyPem" => pem} | _]) when is_binary(pem), do: pem
  defp public_key_pem(_), do: nil

  defp public_key_owner(%{"owner" => owner}) when is_binary(owner), do: owner
  defp public_key_owner([%{"owner" => owner} | _]) when is_binary(owner), do: owner
  defp public_key_owner(_), do: nil

  # Mastodon exposes languages via `attachment` entries; Pleroma via
  # `source`/`vcard`. We accept the common shapes and default to [].
  defp extract_langs(doc) do
    doc
    |> Map.get("attachment", [])
    |> Enum.filter(fn a -> is_map(a) and a["name"] == "Languages" end)
    |> Enum.flat_map(fn a -> String.split(to_string(a["value"]), ~r/[,;\s]+/, trim: true) end)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  @doc """
  Perform a signed GET returning decoded JSON.
  """
  @spec get_json(String.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def get_json(url, opts \\ []) do
    opts = AmicActivitypub.Signing.merge(opts)

    with {:ok, headers} <- request_headers(url, opts),
         {:ok, response} <- do_get(url, headers, opts) do
      decode(response)
    end
  end

  defp do_get(url, headers, opts) do
    http_client = Keyword.get(opts, :http_client, &default_http_get/3)
    http_client.(url, headers, opts)
  end

  @doc """
  Check that `url` is a safe remote HTTP(S) URL (SSRF guard).

  Rejects non-HTTP(S) schemes, missing hosts, `localhost`, `.local`/`.internal`
  suffixes, and loopback/private/link-local IP literals.
  """
  @spec safe_url?(String.t()) :: boolean()
  def safe_url?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        not blocked_host?(String.downcase(host))

      _ ->
        false
    end
  end

  def safe_url?(_), do: false

  defp blocked_host?(host) do
    host == "localhost" or
      String.ends_with?(host, ".localhost") or
      String.ends_with?(host, ".local") or
      String.ends_with?(host, ".internal") or
      private_ip?(host)
  end

  defp private_ip?(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, {127, _, _, _}} -> true
      {:ok, {10, _, _, _}} -> true
      {:ok, {172, b, _, _}} when b in 16..31 -> true
      {:ok, {192, 168, _, _}} -> true
      {:ok, {169, 254, _, _}} -> true
      {:ok, {0, _, _, _}} -> true
      {:ok, {0, 0, 0, 0, 0, 0, 0, 1}} -> true
      {:ok, {0, 0, 0, 0, 0, 0, 0, 0}} -> true
      {:ok, {a, _, _, _, _, _, _, _}} when Bitwise.band(a, 0xFE00) == 0xFC00 -> true
      {:ok, {a, _, _, _, _, _, _, _}} when Bitwise.band(a, 0xFFC0) == 0xFE80 -> true
      _ -> false
    end
  end

  defp default_http_get(url, headers, _opts) do
    if safe_url?(url) do
      # `retry: false` is deliberate. Req retries 5xx by default, which means
      # hammering a server that is already struggling — the opposite of the
      # politeness this project is built around. Retry policy belongs to Oban
      # (durable, backed off, resumable), not to the HTTP layer.
      case Req.get(url,
             headers: headers,
             redirect: true,
             retry: false,
             receive_timeout: 15_000
           ) do
        {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
          {:ok, body}

        {:ok, %Req.Response{status: status}} ->
          {:error, {:http_status, status}}

        {:error, reason} ->
          {:error, {:http_error, reason}}
      end
    else
      {:error, :unsafe_url}
    end
  end

  defp decode(body) when is_map(body) or is_list(body), do: {:ok, body}

  defp decode(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, reason} -> {:error, {:invalid_json, reason}}
    end
  end

  defp decode(_), do: {:error, :invalid_body}

  defp request_headers(url, opts) do
    base = %{
      "accept" => "application/activity+json, application/ld+json",
      "user-agent" => Keyword.get(opts, :user_agent, default_user_agent())
    }

    case Keyword.get(opts, :private_key) do
      nil ->
        {:ok, base}

      private_key ->
        key_id = Keyword.fetch!(opts, :key_id)
        uri = URI.parse(url)
        path = if uri.query, do: "#{uri.path}?#{uri.query}", else: uri.path || "/"

        headers =
          Map.merge(base, %{
            "host" => if(uri.port in [80, 443], do: uri.host, else: "#{uri.host}:#{uri.port}"),
            "date" => http_date(),
            "digest" => Signature.digest("")
          })

        case Signature.sign("GET", path, headers, key_id: key_id, private_key: private_key) do
          {:ok, signature} -> {:ok, Map.put(headers, "signature", signature)}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc "RFC 1123 date string for the `Date` header."
  @spec http_date(DateTime.t()) :: String.t()
  def http_date(now \\ DateTime.utc_now()) do
    Calendar.strftime(now, "%a, %d %b %Y %H:%M:%S GMT")
  end

  @doc "The User-Agent Amic identifies itself with."
  @spec default_user_agent() :: String.t()
  def default_user_agent do
    "Amic/0.1 (+https://codeberg.org/amic/amic; federated subscription suggestions; opt-out: https://codeberg.org/amic/amic#opt-out)"
  end
end
