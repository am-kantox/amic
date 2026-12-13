defmodule AmicStore.InstanceHealthTest do
  @moduledoc """
  Tests for instance health signals.

  Health is a refinement, not a requirement: an unmeasured host must be neutral
  rather than penalised, and a database failure must degrade to "no signal"
  rather than breaking ranking.
  """
  use AmicStore.DataCase, async: false

  alias AmicStore.{Actor, CrawlBudgetEntry, InstanceHealth, Repo}

  @now ~U[2026-12-13 12:00:00Z]

  defp insert_actor(host, attrs) do
    n = System.unique_integer([:positive])

    {:ok, actor} =
      Repo.insert(
        Actor.changeset(
          %Actor{},
          Map.merge(%{ap_id: "https://#{host}/users/u#{n}", host: host}, attrs)
        )
      )

    # `timestamps/1` sets `updated_at` on insert, so backdating has to be a
    # separate update.
    case Map.get(attrs, :updated_at) do
      nil ->
        actor

      at ->
        actor
        |> Ecto.Changeset.change(updated_at: at)
        |> Repo.update!()
    end
  end

  defp insert_budget(host, count) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {:ok, _} =
      Repo.insert(%CrawlBudgetEntry{
        host: host,
        day: Date.utc_today(),
        count: count,
        inserted_at: now,
        updated_at: now
      })

    :ok
  end

  test "crawl volume counts as evidence" do
    # A host we have requested many times is one we know something about, even
    # with few actors indexed.
    insert_budget("busy.example", 50)

    assert Map.has_key?(InstanceHealth.scores(now: @now), "busy.example")
  end

  describe "scores/1" do
    test "returns an empty map with no data" do
      assert InstanceHealth.scores() == %{}
    end

    test "a healthy host scores high" do
      for _ <- 1..5, do: insert_actor("good.example", %{active: true, updated_at: @now})

      scores = InstanceHealth.scores(now: @now)
      assert scores["good.example"] > 0.8
    end

    test "a host with no active actors scores low" do
      for _ <- 1..5, do: insert_actor("dead.example", %{active: false, updated_at: @now})

      scores = InstanceHealth.scores(now: @now)
      assert scores["dead.example"] < 0.5
    end

    test "a stale host scores lower than a fresh one" do
      old = DateTime.add(@now, -300, :day)

      for _ <- 1..5, do: insert_actor("fresh.example", %{active: true, updated_at: @now})
      for _ <- 1..5, do: insert_actor("stale.example", %{active: true, updated_at: old})

      scores = InstanceHealth.scores(now: @now)
      assert scores["fresh.example"] > scores["stale.example"]
    end

    test "a host with too little evidence is omitted" do
      insert_actor("tiny.example", %{active: true, updated_at: @now})

      refute Map.has_key?(InstanceHealth.scores(now: @now), "tiny.example")
    end

    test "scores are bounded to 0.0..1.0" do
      for _ <- 1..5, do: insert_actor("x.example", %{active: true, updated_at: @now})

      Enum.each(InstanceHealth.scores(now: @now), fn {_host, score} ->
        assert score >= 0.0
        assert score <= 1.0
      end)
    end
  end

  describe "score/2" do
    test "returns neutral for an unknown host" do
      assert InstanceHealth.score("unknown.example") == 0.5
    end

    test "returns the computed score for a known host" do
      for _ <- 1..5, do: insert_actor("known.example", %{active: true, updated_at: @now})

      assert InstanceHealth.score("known.example", now: @now) > 0.8
    end
  end

  describe "report/1" do
    test "returns an empty list with no data" do
      assert InstanceHealth.report() == []
    end

    test "lists hosts worst first" do
      for _ <- 1..5, do: insert_actor("good.example", %{active: true, updated_at: @now})
      for _ <- 1..5, do: insert_actor("bad.example", %{active: false, updated_at: @now})

      hosts = InstanceHealth.report(now: @now) |> Enum.map(& &1.host)
      assert hosts == ["bad.example", "good.example"]
    end

    test "includes the contributing signals" do
      for _ <- 1..5, do: insert_actor("a.example", %{active: true, updated_at: @now})

      [row] = InstanceHealth.report(now: @now)
      assert row.actors == 5
      assert is_float(row.liveness)
      assert is_float(row.recency)
      assert is_float(row.score)
    end
  end

  describe "degradation" do
    test "an empty health map makes the Score signal drop out" do
      # AmicCore.Score treats an empty map as "no signal" rather than penalising
      # everyone, so ranking still works without health data.
      assert AmicCore.Score.instance_health(AmicCore.Graph.new(), "anyone", %{}) == 0.0
    end
  end
end
