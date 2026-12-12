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
end
