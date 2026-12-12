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
end
