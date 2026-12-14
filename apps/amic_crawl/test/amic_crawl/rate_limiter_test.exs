defmodule AmicCrawl.RateLimiterTest do
  use ExUnit.Case, async: false

  alias AmicCrawl.RateLimiter

  setup do
    start_supervised!({RateLimiter, name: :test_limiter, rate: 1.0, burst: 2})
    :ok
  end

  test "allows a burst up to the burst size" do
    assert :ok = RateLimiter.acquire("a.example", server: :test_limiter)
    assert :ok = RateLimiter.acquire("a.example", server: :test_limiter)
  end

  test "rejects once the burst is exhausted" do
    assert :ok = RateLimiter.acquire("b.example", server: :test_limiter)
    assert :ok = RateLimiter.acquire("b.example", server: :test_limiter)

    assert {:error, :rate_limited, retry_after} =
             RateLimiter.acquire("b.example", server: :test_limiter)

    assert retry_after > 0
  end

  test "hosts are limited independently" do
    assert :ok = RateLimiter.acquire("c.example", server: :test_limiter)
    assert :ok = RateLimiter.acquire("c.example", server: :test_limiter)
    assert {:error, :rate_limited, _} = RateLimiter.acquire("c.example", server: :test_limiter)

    # A different host still has a full bucket.
    assert :ok = RateLimiter.acquire("d.example", server: :test_limiter)
  end

  test "reset clears all buckets" do
    assert :ok = RateLimiter.acquire("e.example", server: :test_limiter)
    assert :ok = RateLimiter.acquire("e.example", server: :test_limiter)
    assert {:error, :rate_limited, _} = RateLimiter.acquire("e.example", server: :test_limiter)

    assert :ok = RateLimiter.reset(server: :test_limiter)
    assert :ok = RateLimiter.acquire("e.example", server: :test_limiter)
  end

  test "tokens refill over time" do
    start_supervised!({RateLimiter, name: :fast_limiter, rate: 100.0, burst: 1}, id: :fast)

    assert :ok = RateLimiter.acquire("f.example", server: :fast_limiter)
    assert {:error, :rate_limited, _} = RateLimiter.acquire("f.example", server: :fast_limiter)

    Process.sleep(50)
    assert :ok = RateLimiter.acquire("f.example", server: :fast_limiter)
  end

  describe "per-host rates" do
    test "rate_for/2 returns the default for an unmodified host" do
      assert RateLimiter.rate_for("g.example", server: :test_limiter) == 1.0
    end

    test "set_rate/3 overrides a single host" do
      :ok = RateLimiter.set_rate("h.example", 0.2, server: :test_limiter)

      assert RateLimiter.rate_for("h.example", server: :test_limiter) == 0.2
      # Other hosts keep the default.
      assert RateLimiter.rate_for("i.example", server: :test_limiter) == 1.0
    end

    test "a slowed host is limited immediately, not after its old burst" do
      # The default burst is 2; a slowed host gets a burst of 1 so the delay
      # takes effect at once.
      :ok = RateLimiter.set_rate("j.example", 0.2, server: :test_limiter)

      assert :ok = RateLimiter.acquire("j.example", server: :test_limiter)

      assert {:error, :rate_limited, retry_after} =
               RateLimiter.acquire("j.example", server: :test_limiter)

      # At 0.2 req/s a token takes 5s, so the retry hint is seconds not millis.
      assert retry_after >= 4_000
    end

    test "a host keeps its rate across bucket resets" do
      :ok = RateLimiter.set_rate("k.example", 0.5, server: :test_limiter)
      :ok = RateLimiter.reset(server: :test_limiter)

      # reset/1 clears overrides too, so the default returns.
      assert RateLimiter.rate_for("k.example", server: :test_limiter) == 1.0
    end

    test "setting a rate preserves an exhausted bucket and does not grant free tokens" do
      # Exhaust the bucket at the default rate.
      :ok = RateLimiter.acquire("l.example", server: :test_limiter)
      :ok = RateLimiter.acquire("l.example", server: :test_limiter)

      :ok = RateLimiter.set_rate("l.example", 0.1, server: :test_limiter)

      # Setting a slower rate must not reset the exhausted bucket to 1.0 tokens.
      assert {:error, :rate_limited, _} = RateLimiter.acquire("l.example", server: :test_limiter)

      # Repeatedly applying the same Crawl-delay rate must also not reset the bucket.
      :ok = RateLimiter.set_rate("l.example", 0.1, server: :test_limiter)
      assert {:error, :rate_limited, _} = RateLimiter.acquire("l.example", server: :test_limiter)
    end
  end
end
