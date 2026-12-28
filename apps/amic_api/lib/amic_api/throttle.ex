defmodule AmicApi.Throttle do
  @moduledoc """
  Per-scope, per-client fixed-window rate limiter protecting HTTP discovery and
  documentation endpoints against DoS floods.

  ## Design

  Backed by a bounded ETS table owned by a supervised `GenServer` so it adds no
  database load on the hot path and cannot be exhausted in memory by an attacker
  spraying distinct IPs or cookies (`max_entries` defaults to `50_000`).

  Each scope (e.g. `:openapi`, `:nodeinfo`, `:fep_844e`) has its own `{limit,
  window_seconds}` budget, configurable via:

      config :amic_api, :throttle_limits, %{
        openapi: {20, 60},
        nodeinfo: {20, 60},
        fep_844e: {30, 60}
      }
  """

  use GenServer

  alias AmicStore.LocalUser

  @table :amic_throttle
  @default_max_entries 50_000
  @default_limits %{
    openapi: {20, 60},
    nodeinfo: {20, 60},
    fep_844e: {30, 60}
  }

  @type scope :: atom()
  @type limit_info :: %{
          limit: pos_integer(),
          remaining: non_neg_integer(),
          reset_in: non_neg_integer()
        }
  @type limited_info :: %{
          limit: pos_integer(),
          remaining: 0,
          retry_after: pos_integer()
        }

  @doc "Start the throttle server."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Record a hit for `{scope, client_key}` and check whether it is within budget.

  Returns `{:ok, info}` when permitted or `{:error, :rate_limited, info}` when
  the caller must back off.
  """
  @spec check(scope(), String.t(), keyword()) ::
          {:ok, limit_info()} | {:error, :rate_limited, limited_info()}
  def check(scope, client_key, opts \\ []) when is_atom(scope) and is_binary(client_key) do
    {default_limit, default_window} = limits_for(scope)
    limit = Keyword.get(opts, :limit, default_limit)
    window = Keyword.get(opts, :window_seconds, default_window)
    now = Keyword.get_lazy(opts, :now, &now_seconds/0)
    server = Keyword.get(opts, :server, __MODULE__)

    GenServer.call(server, {:check, {scope, client_key}, limit, window, now}, 5_000)
  end

  @doc """
  Derive a stable throttle key from `conn`: `"user:<id>"` when an active user
  session is present, otherwise `"ip:<addr>"`.

  `X-Forwarded-For` is only consulted when `conn.remote_ip` is loopback, so a
  directly-connected caller cannot spoof arbitrary IPs to bypass the limiter.
  """
  @spec client_key(Plug.Conn.t()) :: String.t()
  def client_key(%Plug.Conn{} = conn) do
    case conn.assigns[:current_user] do
      %LocalUser{id: id, status: "active"} when not is_nil(id) ->
        "user:#{id}"

      _ ->
        "ip:#{client_ip(conn)}"
    end
  end

  @doc """
  Return `{limit, window_seconds}` configured for `scope`.
  """
  @spec limits_for(scope()) :: {pos_integer(), pos_integer()}
  def limits_for(scope) when is_atom(scope) do
    overrides = Application.get_env(:amic_api, :throttle_limits, %{})
    Map.get(overrides, scope) || Map.get(@default_limits, scope, {20, 60})
  end

  @doc """
  Clear all throttle counters. Intended for tests and operator intervention.
  """
  @spec clear() :: :ok
  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  # --- GenServer callbacks --------------------------------------------------

  @impl true
  def init(_opts) do
    ensure_table()
    {:ok, %{}}
  end

  @impl true
  def handle_call({:check, key, limit, window, now}, _from, state) do
    ensure_table()

    reply =
      case :ets.lookup(@table, key) do
        [{^key, count, expires_at}] when expires_at > now ->
          if count >= limit do
            {:error, :rate_limited,
             %{limit: limit, remaining: 0, retry_after: max(expires_at - now, 1)}}
          else
            new_count = count + 1
            :ets.insert(@table, {key, new_count, expires_at})

            {:ok,
             %{
               limit: limit,
               remaining: max(limit - new_count, 0),
               reset_in: max(expires_at - now, 0)
             }}
          end

        _expired_or_missing ->
          evict_if_full(now)
          expires_at = now + window
          :ets.insert(@table, {key, 1, expires_at})
          {:ok, %{limit: limit, remaining: max(limit - 1, 0), reset_in: window}}
      end

    {:reply, reply, state}
  end

  # --- helpers --------------------------------------------------------------

  defp client_ip(%Plug.Conn{remote_ip: remote_ip} = conn) do
    if loopback?(remote_ip) do
      case Plug.Conn.get_req_header(conn, "x-forwarded-for") do
        [header | _] ->
          header
          |> String.split(",", parts: 2)
          |> List.first()
          |> to_string()
          |> String.trim()
          |> case do
            "" -> format_ip(remote_ip)
            ip -> ip
          end

        _ ->
          format_ip(remote_ip)
      end
    else
      format_ip(remote_ip)
    end
  end

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_), do: false

  defp format_ip(ip) when is_tuple(ip) do
    ip |> :inet.ntoa() |> to_string()
  end

  defp format_ip(_), do: "unknown"

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined -> :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
      _ref -> @table
    end
  rescue
    ArgumentError -> @table
  end

  defp evict_if_full(now) do
    max = Application.get_env(:amic_api, :throttle_max_entries, @default_max_entries)

    if :ets.info(@table, :size) >= max do
      expired =
        :ets.foldl(
          fn {k, _count, expires_at}, acc -> if expires_at <= now, do: [k | acc], else: acc end,
          [],
          @table
        )

      Enum.each(expired, &:ets.delete(@table, &1))

      if :ets.info(@table, :size) >= max do
        target = max - max(div(max, 10), 1)

        victims =
          :ets.foldl(fn {k, _count, exp}, acc -> [{exp, k} | acc] end, [], @table)
          |> Enum.sort()
          |> Enum.take(max(:ets.info(@table, :size) - target, 1))

        Enum.each(victims, fn {_exp, k} -> :ets.delete(@table, k) end)
      end
    end
  end

  defp now_seconds, do: System.monotonic_time(:second)
end
