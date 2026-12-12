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
          following: String.t() | nil,
          followers: String.t() | nil,
          public_key_pem: String.t() | nil,
          discoverable: boolean(),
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
  Fetch an ordered collection and return the item URLs.

  Handles both the inline (`orderedItems` present) and paginated
  (`first` pointing at a page) shapes, since instances differ.

  ## Options

    * `:max_pages` — cap on pages followed (default `5`)
  """
  @spec fetch_collection(String.t(), keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def fetch_collection(url, opts \\ []) do
    max_pages = Keyword.get(opts, :max_pages, 5)
    do_fetch_collection(url, opts, max_pages, [])
  end

  defp do_fetch_collection(_url, _opts, 0, acc), do: {:ok, Enum.reverse(acc)}

  defp do_fetch_collection(url, opts, pages_left, acc) do
    case get_json(url, opts) do
      {:ok, %{"orderedItems" => items}} when is_list(items) ->
        {:ok, Enum.reverse(acc) ++ Enum.map(items, &item_id/1)}

      {:ok, %{"items" => items}} when is_list(items) ->
        {:ok, Enum.reverse(acc) ++ Enum.map(items, &item_id/1)}

      {:ok, %{"first" => first}} ->
        do_fetch_collection(page_url(first), opts, pages_left - 1, acc)

      {:ok, _other} ->
        {:ok, Enum.reverse(acc)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp page_url(%{"id" => id}), do: id
  defp page_url(url) when is_binary(url), do: url
  defp page_url(_), do: nil

  defp item_id(%{"id" => id}), do: id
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
      following: collection_url(doc["following"]),
      followers: collection_url(doc["followers"]),
      public_key_pem: public_key_pem(doc["publicKey"]),
      discoverable: Map.get(doc, "discoverable", true),
      langs: extract_langs(doc)
    }
  end

  defp collection_url(%{"id" => id}), do: id
  defp collection_url(url) when is_binary(url), do: url
  defp collection_url(_), do: nil

  defp public_key_pem(%{"publicKeyPem" => pem}) when is_binary(pem), do: pem
  defp public_key_pem([%{"publicKeyPem" => pem} | _]) when is_binary(pem), do: pem
  defp public_key_pem(_), do: nil

  # Mastodon exposes languages via `attachment` entries; Pleroma via
  # `source`/`vcard`. We accept the common shapes and default to [].
  defp extract_langs(doc) do
    doc
    |> Map.get("attachment", [])
    |> Enum.filter(&is_map/1)
    |> Enum.filter(fn a -> a["name"] == "Languages" end)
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
    with {:ok, headers} <- request_headers(url, opts),
         {:ok, response} <- do_get(url, headers, opts) do
      decode(response)
    end
  end

  defp do_get(url, headers, opts) do
    http_client = Keyword.get(opts, :http_client, &default_http_get/3)
    http_client.(url, headers, opts)
  end

  defp default_http_get(url, headers, _opts) do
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
            "host" => uri.host,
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
    "Amic/0.1 (+https://github.com/amic/amic; federated friend suggestions; opt-out: /optout)"
  end
end
