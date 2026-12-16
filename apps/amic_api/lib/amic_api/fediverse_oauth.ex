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

  alias AmicActivitypub.Client
  alias AmicApi.{ActorId, UserFederation}
  alias AmicStore.Accounts

  @scopes "read:accounts"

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
      cond do
        trimmed == "" ->
          nil

        true ->
          case ActorId.extract_handle(trimmed) do
            {:ok, {h, _user}} ->
              h

            :error ->
              parse_bare_host(trimmed)
          end
      end

    with h when is_binary(h) and h != "" <- host,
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
         {:ok, user} <- Accounts.find_or_create_federated_user(remote_info, opts) do
      {:ok, user, sanitize_return_to(state_rec.return_to)}
    else
      nil -> {:error, :oauth_app_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def complete(_, _, _), do: {:error, :missing_oauth_params}

  # ---------------------------------------------------------------------------
  # Remote OAuth2 HTTP steps
  # ---------------------------------------------------------------------------

  defp ensure_oauth_app(host, redirect_uri, opts) do
    case Accounts.get_oauth_app(host, redirect_uri) do
      %{} = app ->
        {:ok, app}

      nil ->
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
      {:ok, %{"access_token" => token}} when is_binary(token) and token != "" ->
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
      {:ok, %{"username" => username} = acct} when is_binary(username) and username != "" ->
        external_ap_id =
          case acct["url"] do
            u when is_binary(u) and u != "" ->
              # Prefer canonical /users/<username> when the instance returns a /@<username> profile URL.
              case URI.parse(u) do
                %URI{scheme: "https", host: uhost, path: "/@" <> u_name} when is_binary(uhost) ->
                  "https://#{String.downcase(uhost)}/users/#{u_name}"

                _ ->
                  ActorId.normalize_url(u)
              end

            _ ->
              "https://#{host}/users/#{username}"
          end

        {:ok,
         %{
           external_ap_id: external_ap_id,
           host: host,
           username: username,
           display_name: acct["display_name"],
           bio: strip_html(acct["note"])
         }}

      {:ok, _} ->
        {:error, :verify_credentials_failed}

      {:error, reason} ->
        {:error, {:verify_credentials_failed, reason}}
    end
  end

  defp http_request(method, url, body, headers, opts) do
    if not Client.safe_url?(url) do
      {:error, :unsafe_url}
    else
      client =
        Keyword.get(opts, :http_client) ||
          Application.get_env(:amic_api, :fediverse_oauth_http_client) ||
          (&default_http_request/4)

      client.(method, url, body, headers)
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

  defp decode_body(body) when is_map(body), do: {:ok, body}

  defp decode_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> {:ok, map}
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
      %URI{host: host} when is_binary(host) and host != "" -> String.downcase(host)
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
