defmodule AmicApi.FediverseOAuth do
  @moduledoc """
  Transparent "Sign in with Fediverse" via dynamic OAuth2 app registration
  (supported by Mastodon, Pleroma, Akkoma, GoToSocial, Pixelfed, Hometown,
  Glitch-soc, Mitra, and other Mastodon-compatible instances).

  ## Flow

  1. The user supplies their Fediverse handle (`@alice@mastodon.social`),
     profile URL, or instance domain (`mastodon.social`).
  2. Amic validates the host against the SSRF guard (`AmicActivitypub.Client.safe_url?/1`),
     registers an OAuth2 client once per instance (`POST /api/v1/apps`,
     `read:accounts` scope only), and caches `client_id` + AES-256-GCM encrypted
     `client_secret` in `fediverse_oauth_apps`.
  3. Amic stores a single-use, 10-minute CSRF `state` token and redirects the
     browser to `https://<host>/oauth/authorize`.
  4. On callback (`/v1/auth/fediverse/callback`), Amic consumes the state,
     exchanges the code at `/oauth/token`, verifies identity via
     `/api/v1/accounts/verify_credentials`, discards the remote access token,
     and transparently finds or provisions an active local user + session.
  """

  import Ecto.Query

  alias AmicActivitypub.Client
  alias AmicApi.{ActorId, AutoCrawl, GraphCache, UserFederation}
  alias AmicCrawl.Store.Ecto, as: CrawlStore
  alias AmicNlp.{Content, Language}
  alias AmicStore.{Accounts, Actor, OptOutEntry, Repo}

  require Logger

  @scopes "read:accounts read:follows read:statuses"
  @max_import_posts 100
  @max_status_pages 3
  @max_following_pages 2
  @max_first_circle_crawl 20

  @doc "The OAuth2 callback URL advertised to remote Fediverse instances."
  @spec callback_url() :: String.t()
  def callback_url do
    UserFederation.base_url() <> "/v1/auth/fediverse/callback"
  end

  @doc """
  Extract and SSRF-validate a Fediverse instance hostname from a handle,
  profile URL, or bare domain.
  """
  @spec extract_host(String.t() | nil) :: {:ok, String.t()} | {:error, :invalid_instance}
  def extract_host(input) when is_binary(input) do
    trimmed = String.trim(input)

    host =
      if trimmed == "" do
        nil
      else
        case ActorId.extract_handle(trimmed) do
          {:ok, {h, _user}} ->
            h

          :error ->
            parse_bare_host(trimmed)
        end
      end

    with <<_::utf8, _::binary>> = h <- host,
         true <- String.contains?(h, "."),
         true <- Client.safe_url?("https://#{h}/api/v1/apps") do
      {:ok, String.downcase(h)}
    else
      _ -> {:error, :invalid_instance}
    end
  end

  def extract_host(_), do: {:error, :invalid_instance}

  @doc """
  Begin a federated OAuth2 login for `instance_or_handle`.

  Returns `{:ok, authorize_url}` or `{:error, reason}`.
  """
  @spec start(String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def start(instance_or_handle, opts \\ []) do
    redirect_uri = Keyword.get(opts, :redirect_uri, callback_url())
    return_to = sanitize_return_to(Keyword.get(opts, :return_to))

    with {:ok, host} <- extract_host(instance_or_handle),
         {:ok, app} <- ensure_oauth_app(host, redirect_uri, opts),
         {:ok, raw_state, _state_rec} <- Accounts.create_oauth_state(host, return_to: return_to) do
      query =
        URI.encode_query(%{
          "client_id" => app.client_id,
          "redirect_uri" => redirect_uri,
          "response_type" => "code",
          "scope" => @scopes,
          "state" => raw_state
        })

      {:ok, "https://#{host}/oauth/authorize?#{query}"}
    end
  end

  @doc """
  Complete a federated OAuth2 login from callback `code` and `state`.

  Returns `{:ok, user, return_to}` or `{:error, reason}`.
  """
  @spec complete(String.t() | nil, String.t() | nil, keyword()) ::
          {:ok, AmicStore.LocalUser.t(), String.t()} | {:error, term()}
  def complete(code, state, opts \\ [])

  def complete(code, state, opts)
      when is_binary(code) and code != "" and is_binary(state) and state != "" do
    redirect_uri = Keyword.get(opts, :redirect_uri, callback_url())

    with {:ok, state_rec} <- Accounts.consume_oauth_state(state),
         app when not is_nil(app) <- Accounts.get_oauth_app(state_rec.host, redirect_uri),
         {:ok, client_secret} <- Accounts.decrypt_oauth_secret(app),
         {:ok, access_token} <-
           exchange_code(state_rec.host, app.client_id, client_secret, redirect_uri, code, opts),
         {:ok, remote_info} <- verify_credentials(state_rec.host, access_token, opts),
         {:ok, user} <- Accounts.find_or_create_federated_user(remote_info, opts),
         {:ok, user} <- Accounts.enable_self_import(user, access_token) do
      # Run initial self-import immediately and mark synced; daily Oban cron
      # keeps follows and latest 100 public toots fresh thereafter.
      :ok = maybe_import_self_profile(state_rec.host, remote_info, access_token, opts)
      {:ok, user} = Accounts.mark_self_import_synced(user)
      {:ok, user, sanitize_return_to(state_rec.return_to)}
    else
      nil -> {:error, :oauth_app_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def complete(_, _, _), do: {:error, :missing_oauth_params}

  @doc """
  Run a live self-import sync for a federated `LocalUser` using their encrypted
  stored OAuth token.

  If the remote instance reports `401`/`403` (token revoked), automatically
  wipes the stored token and disables live self-import.
  """
  @spec sync_user(AmicStore.LocalUser.t(), keyword()) ::
          {:ok, AmicStore.LocalUser.t()} | {:error, term()}
  def sync_user(user, opts \\ [])

  def sync_user(%AmicStore.LocalUser{self_import_enabled: false}, _opts),
    do: {:error, :self_import_disabled}

  def sync_user(%AmicStore.LocalUser{external_host: <<_::utf8, _::binary>> = host} = user, opts) do
    with {:ok, token} <- Accounts.decrypt_oauth_token(user),
         {:ok, remote_info} <- verify_credentials(host, token, opts) do
      :ok = do_import_self_profile(host, remote_info, token, opts)
      Accounts.mark_self_import_synced(user)
    else
      {:error, {:verify_credentials_failed, {:http_status, status}}} when status in [401, 403] ->
        _ = Accounts.disable_self_import(user, "token_revoked")
        {:error, :token_revoked}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def sync_user(_, _opts), do: {:error, :not_federated_user}

  # ---------------------------------------------------------------------------
  # Remote OAuth2 HTTP steps
  # ---------------------------------------------------------------------------

  defp ensure_oauth_app(host, redirect_uri, opts) do
    case Accounts.get_oauth_app(host, redirect_uri) do
      %{scopes: @scopes} = app ->
        {:ok, app}

      _ ->
        register_remote_app(host, redirect_uri, opts)
    end
  end

  defp register_remote_app(host, redirect_uri, opts) do
    url = "https://#{host}/api/v1/apps"

    body = %{
      "client_name" => "Amic",
      "redirect_uris" => redirect_uri,
      "scopes" => @scopes,
      "website" => UserFederation.base_url()
    }

    case http_request(:post, url, body, [], opts) do
      {:ok, %{"client_id" => cid, "client_secret" => csec}}
      when is_binary(cid) and cid != "" and is_binary(csec) and csec != "" ->
        Accounts.save_oauth_app(%{
          host: host,
          client_id: cid,
          client_secret: csec,
          redirect_uri: redirect_uri,
          scopes: @scopes
        })

      {:ok, _} ->
        {:error, :app_registration_failed}

      {:error, reason} ->
        {:error, {:app_registration_failed, reason}}
    end
  end

  defp exchange_code(host, client_id, client_secret, redirect_uri, code, opts) do
    url = "https://#{host}/oauth/token"

    body = %{
      "grant_type" => "authorization_code",
      "code" => code,
      "client_id" => client_id,
      "client_secret" => client_secret,
      "redirect_uri" => redirect_uri,
      "scope" => @scopes
    }

    case http_request(:post, url, body, [], opts) do
      {:ok, %{"access_token" => <<_::utf8, _::binary>> = token}} ->
        {:ok, token}

      {:ok, _} ->
        {:error, :token_exchange_failed}

      {:error, reason} ->
        {:error, {:token_exchange_failed, reason}}
    end
  end

  defp verify_credentials(host, access_token, opts) do
    url = "https://#{host}/api/v1/accounts/verify_credentials"
    headers = [{"authorization", "Bearer #{access_token}"}]

    case http_request(:get, url, nil, headers, opts) do
      {:ok, %{"username" => <<_::utf8, _::binary>> = username} = acct} ->
        external_ap_id = canonical_account_ap_id(host, acct)

        {:ok,
         %{
           remote_id: acct["id"] && to_string(acct["id"]),
           external_ap_id: external_ap_id,
           host: host,
           username: username,
           display_name: acct["display_name"],
           bio: strip_html(acct["note"]),
           discoverable: Map.get(acct, "discoverable", true) != false
         }}

      {:ok, _} ->
        {:error, :verify_credentials_failed}

      {:error, reason} ->
        {:error, {:verify_credentials_failed, reason}}
    end
  end

  defp canonical_account_ap_id(host, acct) do
    username = acct["username"]

    case acct["url"] do
      <<_::utf8, _::binary>> = u ->
        case URI.parse(u) do
          %URI{scheme: "https", host: uhost, path: "/@" <> u_name} when is_binary(uhost) ->
            "https://#{String.downcase(uhost)}/users/#{u_name}"

          _ ->
            ActorId.normalize_url(u)
        end

      _ ->
        "https://#{host}/users/#{username}"
    end
  end

  # ---------------------------------------------------------------------------
  # Self-import (follows + up to 100 latest public toots) on login
  # ---------------------------------------------------------------------------

  defp maybe_import_self_profile(host, remote_info, access_token, opts) do
    if Keyword.get(opts, :import_profile, true) do
      do_import_self_profile(host, remote_info, access_token, opts)
    else
      :ok
    end
  rescue
    err ->
      Logger.warning(
        "amic: self-import failed for #{remote_info.external_ap_id}: #{inspect(err)}"
      )

      :ok
  end

  defp do_import_self_profile(host, remote_info, access_token, opts) do
    ap_id = remote_info.external_ap_id

    _ =
      CrawlStore.upsert_actor(%{
        id: ap_id,
        preferred_username: remote_info.username,
        name: remote_info.display_name,
        discoverable: remote_info.discoverable,
        opted_out: false,
        langs: []
      })

    _ = CrawlStore.set_crawl_circle(ap_id, 0)

    case remote_info.remote_id do
      <<_::utf8, _::binary>> = id ->
        headers = [{"authorization", "Bearer #{access_token}"}]
        import_self_following(host, id, ap_id, headers, opts)
        import_self_statuses(host, id, ap_id, headers, opts)
        GraphCache.invalidate_actor(ap_id)
        :ok

      _ ->
        :ok
    end
  end

  defp import_self_following(host, remote_id, ap_id, headers, opts) do
    targets =
      for acct <-
            fetch_following_pages(host, remote_id, headers, opts, @max_following_pages, nil, []),
          target_url = canonical_account_ap_id(host, acct),
          Client.safe_url?(target_url),
          uniq: true do
        target_url
      end

    Enum.each(targets, fn target_url ->
      _ = CrawlStore.insert_follow(ap_id, target_url)
    end)

    _ = CrawlStore.mark_follows_crawled(ap_id)
    enqueue_uncrawled_first_circle(targets, opts)
  end

  defp enqueue_uncrawled_first_circle([], _opts), do: :ok

  defp enqueue_uncrawled_first_circle(targets, opts) do
    enqueuer =
      Keyword.get(opts, :enqueue, fn url ->
        AutoCrawl.maybe_enqueue(url, max_depth: 1, max_actors: 40, priority: 1)
      end)

    targets
    |> uncrawled_ap_ids()
    |> Enum.take(@max_first_circle_crawl)
    |> Enum.each(&safe_enqueue(enqueuer, &1))

    :ok
  end

  defp safe_enqueue(enqueuer, url) do
    enqueuer.(url)
  rescue
    _ -> :ok
  end

  defp uncrawled_ap_ids(ap_ids) do
    Repo.all(
      from(a in Actor,
        left_join: o in OptOutEntry,
        on: o.ap_id == a.ap_id,
        where:
          a.ap_id in ^ap_ids and
            is_nil(a.follows_crawled_at) and
            a.discoverable == true and
            a.opted_out == false and
            a.active == true and
            is_nil(o.ap_id),
        select: a.ap_id
      )
    )
  rescue
    _ -> []
  end

  defp fetch_following_pages(host, remote_id, headers, opts, pages_left, max_id, acc) do
    qs =
      if max_id,
        do: "limit=80&max_id=#{URI.encode_www_form(to_string(max_id))}",
        else: "limit=80"

    url = "https://#{host}/api/v1/accounts/#{URI.encode_www_form(remote_id)}/following?#{qs}"

    case http_request(:get, url, nil, headers, opts) do
      {:ok, list} when is_list(list) and list != [] ->
        next_acc = acc ++ list

        case {List.last(list), Enum.drop(list, 79)} do
          {%{"id" => last_id}, [_ | _]} when pages_left > 1 ->
            fetch_following_pages(
              host,
              remote_id,
              headers,
              opts,
              pages_left - 1,
              last_id,
              next_acc
            )

          _ ->
            next_acc
        end

      _ ->
        acc
    end
  end

  defp import_self_statuses(host, remote_id, ap_id, headers, opts) do
    statuses =
      fetch_status_pages(host, remote_id, headers, opts, @max_status_pages, nil, [])
      |> Enum.filter(fn st ->
        is_map(st) and st["visibility"] == "public" and is_binary(st["content"]) and
          st["content"] != ""
      end)
      |> Enum.take(@max_import_posts)

    parsed_posts =
      Enum.map(statuses, fn st ->
        text = st["content"]

        langs =
          case Language.detect(text) do
            {:ok, lang, _} -> [lang]
            _ -> []
          end

        hashtags = extract_status_hashtags(st)
        topics = Content.extract_terms(text, hashtags: hashtags)
        published_at = parse_datetime(st["created_at"])
        post_ap_id = st["uri"] || st["url"] || "#{ap_id}/statuses/#{st["id"]}"

        _ =
          CrawlStore.upsert_post(ap_id, %{
            ap_id: post_ap_id,
            published_at: published_at,
            langs: langs,
            topics: topics,
            text: text
          })

        %{
          topics: topics,
          langs: langs,
          published_at: published_at,
          text: text,
          hashtags: hashtags
        }
      end)

    if parsed_posts != [] do
      extra_topics =
        case AmicCrawl.ContentSummary.maybe_summarise(ap_id, parsed_posts) do
          {:ok, %{topics: llm_topics}} -> llm_topics
          _ -> []
        end

      profile =
        Content.build_profile(parsed_posts,
          max_posts: @max_import_posts,
          extra_topics: extra_topics
        )

      _ = CrawlStore.upsert_topics(ap_id, profile)

      langs =
        parsed_posts
        |> Enum.flat_map(& &1.langs)
        |> Enum.frequencies()
        |> Enum.sort_by(fn {lang, count} -> {-count, lang} end)
        |> Enum.map(fn {lang, _count} -> lang end)

      if langs != [] do
        case Repo.get_by(Actor, ap_id: ap_id) do
          %Actor{} = actor ->
            merged = Enum.uniq((actor.langs || []) ++ langs)
            _ = actor |> Actor.changeset(%{langs: merged}) |> Repo.update()

          nil ->
            :ok
        end
      end
    end
  end

  defp fetch_status_pages(host, remote_id, headers, opts, pages_left, max_id, acc) do
    if length(acc) >= @max_import_posts do
      acc
    else
      qs =
        "limit=40&exclude_reblogs=true" <>
          if(max_id, do: "&max_id=#{URI.encode_www_form(to_string(max_id))}", else: "")

      url = "https://#{host}/api/v1/accounts/#{URI.encode_www_form(remote_id)}/statuses?#{qs}"

      case http_request(:get, url, nil, headers, opts) do
        {:ok, list} when is_list(list) and list != [] ->
          next_acc = acc ++ list

          case {List.last(list), Enum.drop(list, 39)} do
            {%{"id" => last_id}, [_ | _]} when pages_left > 1 ->
              fetch_status_pages(
                host,
                remote_id,
                headers,
                opts,
                pages_left - 1,
                last_id,
                next_acc
              )

            _ ->
              next_acc
          end

        _ ->
          acc
      end
    end
  end

  defp extract_status_hashtags(%{"tags" => tags}) when is_list(tags) do
    tags
    |> Enum.flat_map(fn
      %{"name" => name} when is_binary(name) ->
        bare = name |> String.trim() |> String.trim_leading("#")
        if bare != "", do: ["#" <> bare], else: []

      _ ->
        []
    end)
    |> Enum.uniq_by(&String.downcase/1)
  end

  defp extract_status_hashtags(_), do: []

  defp parse_datetime(str) when is_binary(str) do
    case DateTime.from_iso8601(str) do
      {:ok, dt, _} -> DateTime.truncate(dt, :second)
      _ -> nil
    end
  end

  defp parse_datetime(_), do: nil

  defp http_request(method, url, body, headers, opts) do
    if Client.safe_url?(url) do
      client =
        Keyword.get(opts, :http_client) ||
          Application.get_env(:amic_api, :fediverse_oauth_http_client) ||
          (&default_http_request/4)

      client.(method, url, body, headers)
    else
      {:error, :unsafe_url}
    end
  end

  defp default_http_request(method, url, body, extra_headers) do
    headers =
      [
        {"accept", "application/json"},
        {"user-agent", Client.default_user_agent()}
      ] ++ extra_headers

    req_opts =
      [headers: headers, retry: false, receive_timeout: 15_000] ++
        if(body, do: [json: body], else: [])

    result =
      case method do
        :get -> Req.get(url, req_opts)
        :post -> Req.post(url, req_opts)
      end

    case result do
      {:ok, %Req.Response{status: status, body: resp_body}} when status in 200..299 ->
        decode_body(resp_body)

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http_status, status}}

      {:error, reason} ->
        {:error, {:http_error, reason}}
    end
  end

  defp decode_body(body) when is_map(body) or is_list(body), do: {:ok, body}

  defp decode_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} when is_map(decoded) or is_list(decoded) -> {:ok, decoded}
      _ -> {:error, :invalid_json}
    end
  end

  defp decode_body(_), do: {:error, :invalid_body}

  defp parse_bare_host(input) do
    normalized =
      if String.starts_with?(String.downcase(input), ["http://", "https://"]) do
        input
      else
        "https://" <> input
      end

    case URI.parse(normalized) do
      %URI{host: <<_::utf8, _::binary>> = host} -> String.downcase(host)
      _ -> nil
    end
  end

  defp sanitize_return_to(path) when is_binary(path) do
    if String.starts_with?(path, "/") and not String.starts_with?(path, "//") do
      path
    else
      "/"
    end
  end

  defp sanitize_return_to(_), do: "/"

  defp strip_html(nil), do: nil

  defp strip_html(html) when is_binary(html) do
    html
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> String.slice(0, 500)
  end
end
