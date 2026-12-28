defmodule AmicApi.Plugs.Throttle do
  @moduledoc """
  Plug that enforces per-scope request throttling via `AmicApi.Throttle`.

  Attaches `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset`
  headers on every response. When a caller exceeds the budget, responds with
  `429 Too Many Requests`, a `Retry-After` header, and a JSON error body, and
  halts the connection.
  """

  import Plug.Conn

  alias AmicApi.Throttle

  @behaviour Plug

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, opts) do
    scope = Keyword.fetch!(opts, :scope)
    key = Throttle.client_key(conn)

    case Throttle.check(scope, key, Keyword.delete(opts, :scope)) do
      {:ok, %{limit: limit, remaining: remaining, reset_in: reset_in}} ->
        conn
        |> put_resp_header("x-ratelimit-limit", to_string(limit))
        |> put_resp_header("x-ratelimit-remaining", to_string(remaining))
        |> put_resp_header("x-ratelimit-reset", to_string(reset_in))

      {:error, :rate_limited, %{limit: limit, retry_after: retry_after}} ->
        conn
        |> put_resp_content_type("application/json")
        |> put_resp_header("x-ratelimit-limit", to_string(limit))
        |> put_resp_header("x-ratelimit-remaining", "0")
        |> put_resp_header("x-ratelimit-reset", to_string(retry_after))
        |> put_resp_header("retry-after", to_string(retry_after))
        |> send_resp(
          429,
          Jason.encode!(%{
            "error" => "rate_limited",
            "message" => "Too many requests. Try again in #{retry_after} seconds."
          })
        )
        |> halt()
    end
  end
end
