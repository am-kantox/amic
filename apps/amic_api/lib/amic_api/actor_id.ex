defmodule AmicApi.ActorId do
  @moduledoc """
  Canonicalization and lookup of Fediverse actor identifiers.

  Users paste many forms of the same Fediverse identity:

    * ActivityPub IDs: `https://mastodon.social/users/alice`
    * Web profile URLs: `https://mastodon.social/@alice`,
      `https://misskey.io/@alice`, `https://lemmy.world/u/alice`,
      `https://lemmy.world/c/elixir`, `https://friends.deko.cloud/profile/alice`,
      `https://peertube.social/accounts/alice`, `https://peertube.social/a/alice`,
      `https://bookwyrm.social/user/alice`, `https://pixelfed.social/alice`,
      `https://blog.example/author/alice`, `https://hub.example/channel/alice`
    * Remote profile URLs viewed on another instance:
      `https://fosstodon.org/@alice@mastodon.social`,
      `https://lemmy.ml/u/alice@lemmy.world`,
      `https://lemmy.ml/c/elixir@lemmy.world`
    * Handles: `@alice@mastodon.social`, `alice@mastodon.social`,
      `acct:alice@mastodon.social`, `!elixir@lemmy.world`

  Amic indexes actors by their canonical ActivityPub `id` (`actors.ap_id`),
  together with `host` and `preferred_username`. This module bridges user input
  to the indexed actor without making synchronous outbound HTTP requests on the
  API request path.
  """

  import Ecto.Query

  alias AmicStore.{Actor, Repo}

  # Single-segment paths that are clearly not usernames.
  @reserved_segments MapSet.new([
                       "about",
                       "actor",
                       "api",
                       "auth",
                       "explore",
                       "followers",
                       "following",
                       "health",
                       "home",
                       "inbox",
                       "interact",
                       "local",
                       "media_proxy",
                       "nodeinfo",
                       "oauth",
                       "outbox",
                       "public",
                       "ready",
                       "robots.txt",
                       "search",
                       "settings",
                       "tags",
                       "v1",
                       ".well-known"
                     ])

  # Well-known path prefixes whose single trailing segment is a username/handle.
  @prefixed_actor_paths [
    "users",
    "u",
    "c",
    "m",
    "user",
    "profile",
    "accounts",
    "a",
    "video-channels",
    "channel",
    "author",
    "people",
    "actor"
  ]

  @doc """
  Resolve any user-supplied actor identifier (canonical `ap_id`, web profile
  URL, remote profile URL, or Fediverse handle) to an indexed `AmicStore.Actor`.
  """
  @spec resolve(String.t() | nil) :: {:ok, Actor.t()} | :not_found
  def resolve(input) when is_binary(input) do
    trimmed = String.trim(input)

    if trimmed == "" do
      :not_found
    else
      normalized = normalize_url(trimmed)

      with nil <- Repo.get_by(Actor, ap_id: trimmed),
           nil <- if(normalized != trimmed, do: Repo.get_by(Actor, ap_id: normalized)),
           nil <- lookup_by_handle(trimmed) do
        :not_found
      else
        %Actor{} = actor -> {:ok, actor}
      end
    end
  end

  def resolve(_), do: :not_found

  @doc """
  Resolve `input` to its canonical indexed `ap_id` if present in the store,
  otherwise return the normalized URL (or original input).
  """
  @spec resolve_id(String.t() | nil) :: String.t() | nil
  def resolve_id(input) when is_binary(input) do
    case resolve(input) do
      {:ok, %Actor{ap_id: ap_id}} -> ap_id
      :not_found -> normalize_url(input)
    end
  end

  def resolve_id(other), do: other

  @doc """
  Normalize a user-supplied URL or handle into a crawlable URL string.

  * Trims whitespace and strips `#fragment` and trailing `/` on non-root paths.
  * Lowercases scheme and host.
  * Rewrites cross-instance profile URLs (e.g. `https://a.example/@bob@b.example`)
    to the actor's home instance (`https://b.example/@bob`).
  * Converts handles (`@alice@mastodon.social`, `alice@mastodon.social`,
    `acct:alice@mastodon.social`, `!elixir@lemmy.world`) to HTTPS URLs.
  """
  @spec normalize_url(String.t()) :: String.t()
  def normalize_url(input) when is_binary(input) do
    trimmed = String.trim(input)

    cond do
      trimmed == "" ->
        ""

      String.starts_with?(String.downcase(trimmed), ["http://", "https://"]) ->
        normalize_http_url(trimmed)

      true ->
        case parse_bare_handle(trimmed) do
          {:ok, {:community, host, name}} -> "https://#{host}/c/#{name}"
          {:ok, {:user, host, name}} -> "https://#{host}/@#{name}"
          :error -> trimmed
        end
    end
  end

  def normalize_url(other), do: other

  @doc """
  Extract `{host, username}` from a URL or Fediverse handle.

  Returns `{:ok, {host, username}}` with `host` lowercased, or `:error`.
  """
  @spec extract_handle(String.t() | nil) :: {:ok, {String.t(), String.t()}} | :error
  def extract_handle(input) when is_binary(input) do
    trimmed = String.trim(input)

    cond do
      trimmed == "" ->
        :error

      String.starts_with?(String.downcase(trimmed), ["http://", "https://"]) ->
        extract_handle_from_url(trimmed)

      true ->
        case parse_bare_handle(trimmed) do
          {:ok, {_kind, host, name}} -> {:ok, {host, name}}
          :error -> :error
        end
    end
  end

  def extract_handle(_), do: :error

  @doc """
  Candidate canonical ActivityPub IDs for a handle or profile URL.

  Used as a fallback when an actor row has not yet populated `preferred_username`
  and when checking opt-outs before enqueueing a crawl.
  """
  @spec candidate_ap_ids(String.t() | nil) :: [String.t()]
  def candidate_ap_ids(input) when is_binary(input) do
    trimmed = String.trim(input)
    normalized = normalize_url(trimmed)

    from_handle =
      case extract_handle(trimmed) do
        {:ok, {host, user}} ->
          [
            "https://#{host}/users/#{user}",
            "https://#{host}/u/#{user}",
            "https://#{host}/c/#{user}",
            "https://#{host}/m/#{user}",
            "https://#{host}/user/#{user}",
            "https://#{host}/profile/#{user}",
            "https://#{host}/accounts/#{user}",
            "https://#{host}/video-channels/#{user}",
            "https://#{host}/channel/#{user}",
            "https://#{host}/author/#{user}",
            "https://#{host}/people/#{user}",
            "https://#{host}/actor/#{user}",
            "https://#{host}/@#{user}",
            "https://#{host}/#{user}"
          ]

        :error ->
          []
      end

    ([trimmed, normalized] ++ from_handle)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  def candidate_ap_ids(_), do: []

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp lookup_by_handle(input) do
    case extract_handle(input) do
      {:ok, {host, username}} ->
        down_host = String.downcase(host)
        down_user = String.downcase(username)

        by_username =
          Repo.one(
            from(a in Actor,
              where:
                fragment("lower(?)", a.host) == ^down_host and
                  fragment("lower(?)", a.preferred_username) == ^down_user,
              order_by: [desc_nulls_last: a.indexed_at, asc: a.id],
              limit: 1
            )
          )

        by_username || lookup_by_candidate_ap_ids(input)

      :error ->
        nil
    end
  end

  defp lookup_by_candidate_ap_ids(input) do
    candidates =
      input
      |> candidate_ap_ids()
      |> Enum.map(&String.downcase/1)
      |> Enum.uniq()

    if candidates == [] do
      nil
    else
      Repo.one(
        from(a in Actor,
          where: fragment("lower(?)", a.ap_id) in ^candidates,
          order_by: [desc_nulls_last: a.indexed_at, asc: a.id],
          limit: 1
        )
      )
    end
  end

  defp normalize_http_url(url) do
    uri = URI.parse(url)

    case uri do
      %URI{scheme: scheme, host: host}
      when is_binary(scheme) and is_binary(host) and host != "" ->
        scheme = String.downcase(scheme)
        host = String.downcase(host)
        path = normalize_path(uri.path)

        case remote_profile_target(path) do
          {:ok, {:user, remote_host, user}} ->
            "#{scheme}://#{remote_host}/@#{user}"

          {:ok, {:u, remote_host, user}} ->
            "#{scheme}://#{remote_host}/u/#{user}"

          {:ok, {:c, remote_host, comm}} ->
            "#{scheme}://#{remote_host}/c/#{comm}"

          {:ok, {:m, remote_host, mag}} ->
            "#{scheme}://#{remote_host}/m/#{mag}"

          :none ->
            URI.to_string(%URI{uri | scheme: scheme, host: host, path: path, fragment: nil})
        end

      _ ->
        url
    end
  end

  defp normalize_path(nil), do: nil
  defp normalize_path("/"), do: "/"

  defp normalize_path(path) do
    case String.trim_trailing(path, "/") do
      "" -> "/"
      trimmed -> trimmed
    end
  end

  # Cross-instance profile URLs, e.g. `https://a.example/@alice@b.example` or
  # `https://lemmy.ml/c/elixir@lemmy.world`.
  defp remote_profile_target(nil), do: :none

  defp remote_profile_target(path) do
    segments = String.split(path, "/", trim: true)

    case segments do
      ["@" <> rest] ->
        case split_user_host(rest) do
          {:ok, user, host} -> {:ok, {:user, host, user}}
          :error -> :none
        end

      ["users", rest] ->
        case split_user_host(rest) do
          {:ok, user, host} -> {:ok, {:user, host, user}}
          :error -> :none
        end

      ["u", rest] ->
        case split_user_host(rest) do
          {:ok, user, host} -> {:ok, {:u, host, user}}
          :error -> :none
        end

      ["c", rest] ->
        case split_user_host(rest) do
          {:ok, comm, host} -> {:ok, {:c, host, comm}}
          :error -> :none
        end

      ["m", rest] ->
        case split_user_host(rest) do
          {:ok, mag, host} -> {:ok, {:m, host, mag}}
          :error -> :none
        end

      _ ->
        :none
    end
  end

  defp extract_handle_from_url(url) do
    case URI.parse(url) do
      %URI{host: host, path: path} when is_binary(host) and host != "" and is_binary(path) ->
        host = String.downcase(host)
        segments = path |> normalize_path() |> String.split("/", trim: true)

        case remote_profile_target(normalize_path(path)) do
          {:ok, {_kind, remote_host, name}} ->
            {:ok, {remote_host, name}}

          :none ->
            extract_from_segments(host, segments)
        end

      _ ->
        :error
    end
  end

  defp extract_from_segments(host, ["@" <> user]) when user != "" do
    {:ok, {host, user}}
  end

  defp extract_from_segments(host, [prefix, user])
       when prefix in @prefixed_actor_paths and user != "" do
    {:ok, {host, user}}
  end

  defp extract_from_segments(host, [segment]) when segment != "" do
    if MapSet.member?(@reserved_segments, String.downcase(segment)) or
         String.contains?(segment, ".") do
      :error
    else
      {:ok, {host, segment}}
    end
  end

  defp extract_from_segments(_host, _segments), do: :error

  defp parse_bare_handle(input) do
    cond do
      String.contains?(input, [" ", "/", ":", "\t", "\n"]) and
          not String.starts_with?(String.downcase(input), "acct:") ->
        :error

      String.starts_with?(String.downcase(input), "acct:") ->
        rest = String.slice(input, 5..-1//1)
        parse_user_at_host(rest, :user)

      String.starts_with?(input, "!") ->
        parse_user_at_host(String.trim_leading(input, "!"), :community)

      String.starts_with?(input, "@") ->
        parse_user_at_host(String.trim_leading(input, "@"), :user)

      true ->
        parse_user_at_host(input, :user)
    end
  end

  defp parse_user_at_host(str, kind) do
    case split_user_host(str) do
      {:ok, user, host} -> {:ok, {kind, host, user}}
      :error -> :error
    end
  end

  defp split_user_host(str) do
    case String.split(str, "@") do
      [user, host] when user != "" and host != "" ->
        host = String.downcase(host)

        if valid_host?(host) and not String.contains?(user, ["/", " "]) do
          {:ok, user, host}
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp valid_host?(host) do
    not String.contains?(host, ["/", " ", ":", "@"]) and
      String.contains?(host, ".") and
      not String.starts_with?(host, ".") and
      not String.ends_with?(host, ".")
  end
end
