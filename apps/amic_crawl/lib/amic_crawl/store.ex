defmodule AmicCrawl.Store do
  @moduledoc """
  Behaviour for persisting crawl results.

  The crawler is pure traversal logic; where the results *go* is a separate
  concern. Injecting the store keeps the crawler testable without Postgres and
  leaves room for alternative backends (an in-memory store for dry runs, a
  fixture writer, a future Rust-backed store).

  `AmicCrawl.Store.Ecto` is the production implementation.
  """

  alias AmicActivitypub.Client

  @doc """
  Insert or update an actor document.

  Must be idempotent: crawling the same actor twice is normal.
  """
  @callback upsert_actor(Client.actor_doc()) :: :ok | {:error, term()}

  @doc """
  Record a directed follow edge.

  Must be idempotent and must tolerate targets that have not been visited yet
  (a stub is created and filled in later).
  """
  @callback insert_follow(String.t(), String.t()) :: :ok | {:error, term()}

  @doc """
  Persist a URL that could not be fetched yet.

  Optional: a store that does not implement it simply loses deferred work, which
  is the behaviour before this callback existed. `AmicCrawl.Store.Ecto` persists
  it so a crawl can resume.
  """
  @callback defer_url(String.t(), String.t(), keyword()) :: :ok | {:error, term()}

  @doc """
  URLs for `seed` that are due to be retried.

  Returns `[%{url: url, depth: depth}]`.
  """
  @callback due_urls(String.t(), keyword()) :: [%{url: String.t(), depth: non_neg_integer()}]

  @doc """
  Remove a URL from the deferred queue, having fetched it.
  """
  @callback resolve_url(String.t(), String.t()) :: :ok

  @doc """
  Record that an actor's following collection has been crawled.
  """
  @callback mark_follows_crawled(String.t()) :: :ok | {:error, term()}

  @doc """
  Record an actor's minimum hop distance from a direct crawl request (0 = root,
  1 = first circle, 2 = second circle, ...).
  """
  @callback set_crawl_circle(String.t(), non_neg_integer()) :: :ok | {:error, term()}

  @doc """
  Record that a background worker attempted to crawl an actor's follows.
  """
  @callback mark_follows_attempted(String.t()) :: :ok | {:error, term()}

  @doc """
  Record that a background worker attempted to profile/summarise an actor.
  """
  @callback mark_profile_attempted(String.t()) :: :ok | {:error, term()}

  @optional_callbacks defer_url: 3,
                      due_urls: 2,
                      resolve_url: 2,
                      mark_follows_crawled: 1,
                      set_crawl_circle: 2,
                      mark_follows_attempted: 1,
                      mark_profile_attempted: 1
end
