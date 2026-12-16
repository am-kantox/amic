defmodule AmicApi.Plugs.Session do
  @moduledoc """
  Cookie-backed session loader and CSRF guard for locally registered users.
  """

  import Plug.Conn

  alias AmicStore.{Accounts, Crypto, LocalUser, UserSession}

  @behaviour Plug

  @cookie_name "amic_session"
  @cookie_max_age 60 * 60 * 24 * 30

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    conn = fetch_cookies(conn)

    case Accounts.get_session(conn.cookies[@cookie_name]) do
      {:ok, session, user} ->
        conn
        |> assign(:current_session, session)
        |> assign(:current_user, user)

      :error ->
        conn
        |> assign(:current_session, nil)
        |> assign(:current_user, nil)
    end
  end

  @spec cookie_name() :: String.t()
  def cookie_name, do: @cookie_name

  @spec put_session_cookie(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def put_session_cookie(conn, raw_token) do
    put_resp_cookie(conn, @cookie_name, raw_token,
      http_only: true,
      same_site: "Lax",
      path: "/",
      max_age: @cookie_max_age,
      secure: secure_request?(conn)
    )
  end

  @spec clear_session_cookie(Plug.Conn.t()) :: Plug.Conn.t()
  def clear_session_cookie(conn) do
    delete_resp_cookie(conn, @cookie_name, path: "/", http_only: true, same_site: "Lax")
  end

  @spec require_user(Plug.Conn.t()) ::
          {:ok, LocalUser.t(), UserSession.t()} | {:error, :unauthorized}
  def require_user(conn) do
    case {conn.assigns[:current_user], conn.assigns[:current_session]} do
      {%LocalUser{status: "active"} = user, %UserSession{} = session} ->
        {:ok, user, session}

      _ ->
        {:error, :unauthorized}
    end
  end

  @spec require_admin(Plug.Conn.t()) ::
          {:ok, LocalUser.t(), UserSession.t()} | {:error, :unauthorized | :forbidden}
  def require_admin(conn) do
    case require_user(conn) do
      {:ok, %LocalUser{role: "admin"} = admin, session} -> {:ok, admin, session}
      {:ok, _user, _session} -> {:error, :forbidden}
      {:error, :unauthorized} -> {:error, :unauthorized}
    end
  end

  @spec verify_csrf(Plug.Conn.t(), UserSession.t()) :: :ok | {:error, :invalid_csrf}
  def verify_csrf(conn, %UserSession{csrf_token: expected}) do
    case get_req_header(conn, "x-csrf-token") do
      [provided | _] ->
        if Crypto.secure_compare(provided, expected), do: :ok, else: {:error, :invalid_csrf}

      _ ->
        {:error, :invalid_csrf}
    end
  end

  defp secure_request?(conn) do
    conn.scheme == :https or get_req_header(conn, "x-forwarded-proto") == ["https"]
  end
end
