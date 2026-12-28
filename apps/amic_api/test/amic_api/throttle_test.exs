defmodule AmicApi.ThrottleTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias AmicApi.Throttle
  alias AmicStore.LocalUser

  setup do
    unless Process.whereis(Throttle) do
      start_supervised!(Throttle)
    end

    Throttle.clear()

    on_exit(fn ->
      Throttle.clear()
      Application.delete_env(:amic_api, :throttle_max_entries)
    end)

    :ok
  end

  describe "check/3" do
    test "permits requests up to the limit and rejects subsequent ones with retry_after" do
      now = 1_000

      assert {:ok, %{limit: 2, remaining: 1, reset_in: 60}} =
               Throttle.check(:openapi, "user:1", limit: 2, window_seconds: 60, now: now)

      assert {:ok, %{limit: 2, remaining: 0, reset_in: 55}} =
               Throttle.check(:openapi, "user:1", limit: 2, window_seconds: 60, now: now + 5)

      assert {:error, :rate_limited, %{limit: 2, remaining: 0, retry_after: 50}} =
               Throttle.check(:openapi, "user:1", limit: 2, window_seconds: 60, now: now + 10)
    end

    test "resets after the window elapses" do
      now = 2_000

      assert {:ok, _} =
               Throttle.check(:nodeinfo, "user:1", limit: 1, window_seconds: 30, now: now)

      assert {:error, :rate_limited, _} =
               Throttle.check(:nodeinfo, "user:1", limit: 1, window_seconds: 30, now: now + 29)

      assert {:ok, %{remaining: 0, reset_in: 30}} =
               Throttle.check(:nodeinfo, "user:1", limit: 1, window_seconds: 30, now: now + 30)
    end

    test "isolates different scopes and different clients" do
      now = 3_000

      assert {:ok, _} = Throttle.check(:openapi, "user:1", limit: 1, window_seconds: 60, now: now)

      assert {:error, :rate_limited, _} =
               Throttle.check(:openapi, "user:1", limit: 1, window_seconds: 60, now: now)

      assert {:ok, _} =
               Throttle.check(:nodeinfo, "user:1", limit: 1, window_seconds: 60, now: now)

      assert {:ok, _} = Throttle.check(:openapi, "user:2", limit: 1, window_seconds: 60, now: now)
    end

    test "bounds ETS table size when max_entries is reached" do
      Application.put_env(:amic_api, :throttle_max_entries, 5)
      now = 4_000

      for i <- 1..10 do
        assert {:ok, _} =
                 Throttle.check(:fep_844e, "ip:10.0.0.#{i}",
                   limit: 2,
                   window_seconds: 60,
                   now: now + i
                 )
      end

      assert :ets.info(:amic_throttle, :size) <= 5
    end
  end

  describe "client_key/1" do
    test "uses user id when an active user is assigned" do
      conn =
        conn(:get, "/openapi.json")
        |> assign(:current_user, %LocalUser{id: 42, status: "active"})

      assert Throttle.client_key(conn) == "user:42"
    end

    test "uses x-forwarded-for when remote_ip is loopback" do
      conn =
        conn(:get, "/openapi.json")
        |> Map.put(:remote_ip, {127, 0, 0, 1})
        |> put_req_header("x-forwarded-for", "203.0.113.7, 10.0.0.1")

      assert Throttle.client_key(conn) == "ip:203.0.113.7"
    end

    test "ignores x-forwarded-for when remote_ip is not loopback" do
      conn =
        conn(:get, "/openapi.json")
        |> Map.put(:remote_ip, {198, 51, 100, 9})
        |> put_req_header("x-forwarded-for", "203.0.113.7")

      assert Throttle.client_key(conn) == "ip:198.51.100.9"
    end
  end
end
