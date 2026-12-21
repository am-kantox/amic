defmodule AmicCrawl.Crawler do
  @moduledoc """
  Depth-bounded following-graph crawler.

  Walks out from a seed actor, fetching each actor document and their
  `following` collection, persisting actors and follow edges as it goes.

  ## Politeness

  Every request goes through `AmicCrawl.RateLimiter`. When a host is rate
  limited the crawler does **not** sleep — it records the URL and stops the
  pass, so the caller can reschedule. Blocking a worker on a slow instance
  would starve every other instance.

  ## Testability

  Both collaborators are injected:

    * `:client` — a module implementing `fetch_actor/2` and `fetch_collection/2`
    * `:store` — a module implementing the `AmicCrawl.Store` behaviour

  Tests pass fakes, so traversal, budget, and politeness logic is exercised
  without a network or a database.
  """

  alias AmicActivitypub.Client
  alias AmicCrawl.{Frontier, RateLimiter, Robots}

  require Logger

  @type result :: %{
          actors: non_neg_integer(),
          follows: non_neg_integer(),
          deferred: [String.t()],
          stopped: :exhausted
        }

  @doc """
  Crawl from `seed_url`.

  ## Options

    * `:client` — fetching module (default `AmicActivitypub.Client`)
    * `:store` — persistence module (default `AmicCrawl.Store.Ecto`)
    * `:max_depth` — default `2`
    * `:max_actors` — default `500`
    * `:max_requests_per_host` — default `100`
    * `:rate_limiter` — name of the limiter (default `AmicCrawl.RateLimiter`)
    * `:signing` — keyword passed to the client (`key_id`, `private_key`)
  """
  @spec crawl(String.t(), keyword()) :: {:ok, result()}
  def crawl(seed_url, opts \\ []) do
    store = Keyword.get(opts, :store, AmicCrawl.Store.Ecto)

    ctx = %{
      client: Keyword.get(opts, :client, Client),
      store: store,
      limiter: Keyword.get(opts, :rate_limiter, RateLimiter),
      client_opts: Keyword.get(opts, :signing, []),
      robots: Keyword.get(opts, :robots, :enforce),
      robots_opts: Keyword.get(opts, :robots_opts, []),
      budget: Keyword.get(opts, :budget, :enforce),
      persist_deferred: Keyword.get(opts, :persist_deferred, true),
      crawl_followers: Keyword.get(opts, :crawl_followers, false),
      crawl_outbox:
        Keyword.get(opts, :crawl_outbox, Application.get_env(:amic_crawl, :crawl_outbox, true)),
      seed_circle: Keyword.get(opts, :seed_circle),
      seed: seed_url
    }

    default_max_depth = Application.get_env(:amic_crawl, :max_depth, 2)
    default_max_actors = Application.get_env(:amic_crawl, :max_actors, 500)

    frontier =
      enqueue_deferred(
        Frontier.new(seed_url,
          max_depth: Keyword.get(opts, :max_depth, default_max_depth),
          max_actors: Keyword.get(opts, :max_actors, default_max_actors),
          max_requests_per_host: Keyword.get(opts, :max_requests_per_host, 100)
        ),
        store,
        seed_url,
        opts
      )

    state = %{actors: 0, follows: 0, deferred: [], blocked: 0}

    {:ok, state, stopped} = walk(frontier, state, ctx)
    {:ok, Map.put(state, :stopped, stopped)}
  end

  # Resume work a previous run deferred, so a crawl finishes rather than
  # repeatedly reaching the same wall.
  defp enqueue_deferred(frontier, store, seed, opts) do
    if Keyword.get(opts, :resume, true) and can_resume?(store) do
      Enum.reduce(
        store.due_urls(seed, limit: Keyword.get(opts, :resume_limit, 100)),
        frontier,
        fn %{url: url, depth: depth}, acc ->
          Frontier.push_at(acc, [url], max(depth, 0))
        end
      )
    else
      frontier
    end
  end

  defp walk(frontier, state, ctx) do
    case Frontier.pop(frontier) do
      :exhausted ->
        {:ok, state, :exhausted}

      {:ok, url, depth, frontier} ->
        host = Frontier.host_of(url)

        cond do
          opted_out?(url, ctx) ->
            walk(frontier, state, ctx)

          not permitted?(url, ctx) ->
            # robots.txt forbids this URL. Skip it and carry on: one forbidden
            # path must not stop the whole crawl.
            Logger.info("amic: robots.txt disallows #{url}")
            walk(frontier, %{state | blocked: state.blocked + 1}, ctx)

          not within_budget?(host, ctx) ->
            # One host's budget is spent; other hosts are unaffected, so defer
            # this URL and keep walking rather than ending the run.
            Logger.warning("amic: daily budget exhausted for #{host}")
            walk(frontier, defer(state, url, depth, "budget_exhausted", ctx), ctx)

          true ->
            case RateLimiter.acquire(host, server: ctx.limiter) do
              {:error, :rate_limited, _retry_after} ->
                # A busy host must not stall the whole crawl. Defer this URL and
                # continue: with many hosts in play, stopping on the first busy
                # one means never reaching depth 2.
                walk(frontier, defer(state, url, depth, "rate_limited", ctx), ctx)

              :ok ->
                case visit(url, depth, frontier, state, ctx) do
                  {:ok, frontier, state} ->
                    walk(frontier, state, ctx)

                  {:rate_limited, _id} ->
                    # Same reasoning: the follow-collection fetch was throttled,
                    # but the actor itself is done and other hosts are free.
                    walk(frontier, defer(state, url, depth, "rate_limited", ctx), ctx)
                end
            end
        end
    end
  end

  # Record a deferral in state, and persist it so the next run can resume.
  #
  # Without persistence the crawl reports what it skipped and then forgets it,
  # so a large crawl never finishes — it repeatedly reaches the same wall.
  defp defer(state, url, depth, reason, ctx) do
    if ctx.persist_deferred and can_persist?(ctx.store) do
      case ctx.store.defer_url(url, ctx.seed, depth: depth, reason: reason) do
        :ok -> :ok
        {:error, error} -> Logger.warning("amic: could not persist deferral: #{inspect(error)}")
      end
    end

    %{state | deferred: [url | state.deferred]}
  end

  # `function_exported?/3` returns false for a module that has not been loaded
  # yet, which silently disabled persistence. `Code.ensure_loaded?/1` first.
  defp can_persist?(store) do
    Code.ensure_loaded?(store) and function_exported?(store, :defer_url, 3)
  end

  # robots.txt is advisory for ActivityPub in the letter of the protocol, but an
  # operator who wrote "do not crawl me" has expressed a wish. Honour it.
  #
  # A declared Crawl-delay is applied to the rate limiter here, which is the
  # only place that knows both the host and its robots.txt answer. Parsing a
  # delay and not applying it would look like compliance without being it.
  defp permitted?(_url, %{robots: :ignore}), do: true

  defp permitted?(url, ctx) do
    case Robots.check(url, ctx.robots_opts) do
      {:ok, %{allowed: allowed} = result} ->
        apply_crawl_delay(Frontier.host_of(url), result, ctx)
        allowed

      {:error, reason} ->
        # A server unwell enough to fail its own robots.txt is not one to assume
        # permission from.
        Logger.warning("amic: could not check robots.txt for #{url}: #{inspect(reason)}")
        false
    end
  end

  defp apply_crawl_delay(_host, %{crawl_delay: nil}, _ctx), do: :ok

  defp apply_crawl_delay(host, %{crawl_delay: delay}, ctx) when delay > 0 do
    # Crawl-delay is in seconds per request; the limiter works in requests per
    # second.
    RateLimiter.set_rate(host, 1.0 / delay, server: ctx.limiter)
  end

  defp apply_crawl_delay(_host, _result, _ctx), do: :ok

  # The in-memory frontier caps requests within one run; this caps them across
  # runs, so a scheduled crawl cannot reset its allowance every hour.
  defp within_budget?(_host, %{budget: :ignore}), do: true

  defp within_budget?(host, _ctx) do
    case AmicStore.CrawlBudget.consume(host) do
      :ok ->
        true

      {:error, {:budget_exhausted, _used, _limit}} ->
        false

      {:error, {:budget_unavailable, reason}} ->
        # Fail closed: an outage must not become an unbounded crawl.
        Logger.error("amic: budget check failed for #{host}: #{inspect(reason)}")
        false
    end
  end

  defp opted_out?(url, %{store: AmicCrawl.Store.Ecto}) do
    AmicStore.OptOut.opted_out?(url)
  rescue
    _ -> false
  end

  defp opted_out?(_url, _ctx), do: false

  defp visit(url, depth, frontier, state, ctx) do
    case fetch_actor_with_webfinger(url, ctx) do
      {:ok, doc} ->
        # Fetched successfully: if this URL was previously deferred, it is done.
        resolve_deferred(url, ctx)
        state = persist_actor(doc, state, ctx)
        maybe_set_seed_circle(doc.id, depth, ctx)

        cond do
          Map.get(doc, :opted_out, false) ->
            # FEP-7e9f: actor declared `amic:optedOut: true`. Do not crawl their
            # collections or outbox.
            {:ok, frontier, state}

          Map.get(doc, :discoverable, true) == false or Map.get(doc, :indexable, true) == false ->
            # Respect non-discoverable / non-indexable actors: record metadata
            # so query-time checks know, but do not traverse their social graph
            # or outbox.
            {:ok, frontier, state}

          true ->
            state = maybe_collect_outbox(doc, depth, state, ctx)
            state = maybe_collect_followers(doc, state, ctx)

            # Do not spend a request on the following collection when the frontier
            # would refuse to enqueue anything from it.
            if depth >= frontier.opts[:max_depth] do
              {:ok, frontier, state}
            else
              collect_follows(doc, depth, frontier, state, ctx, url)
            end
        end

      {:error, reason} ->
        # A single unreachable actor must not abort the whole crawl.
        Logger.warning("amic: could not fetch actor #{url}: #{inspect(reason)}")
        {:ok, frontier, state}
    end
  end

  defp fetch_actor_with_webfinger(url, ctx) do
    case ctx.client.fetch_actor(url, ctx.client_opts) do
      {:ok, %{id: <<_::utf8, _::binary>>} = doc} ->
        {:ok, doc}

      {:ok, doc} ->
        # Preserve backwards compatibility for test fakes that omit `:id` unless
        # WebFinger resolves a real actor URL.
        {:ok, doc}

      {:error, reason} ->
        maybe_webfinger_fallback(url, reason, ctx)
    end
  end

  defp maybe_webfinger_fallback(url, original_reason, ctx) do
    with true <-
           Code.ensure_loaded?(ctx.client) and
             function_exported?(ctx.client, :resolve_webfinger, 3),
         {:ok, host, username} <- webfinger_handle(url),
         {:ok, canonical_url} <- ctx.client.resolve_webfinger(host, username, ctx.client_opts),
         true <- canonical_url != url do
      ctx.client.fetch_actor(canonical_url, ctx.client_opts)
    else
      _ -> {:error, original_reason}
    end
  end

  defp webfinger_handle(url) do
    case URI.parse(url) do
      %URI{host: host, path: path} when is_binary(host) and host != "" and is_binary(path) ->
        segments = path |> String.trim_trailing("/") |> String.split("/", trim: true)

        case segments do
          ["@" <> user] when user != "" ->
            {:ok, String.downcase(host), user}

          [prefix, user]
          when prefix in [
                 "users",
                 "u",
                 "c",
                 "m",
                 "user",
                 "profile",
                 "accounts",
                 "a",
                 "video-channels",
                 "channel",
                 "author",
                 "people"
               ] and user != "" ->
            {:ok, String.downcase(host), user}

          _ ->
            :error
        end

      _ ->
        :error
    end
  end

  defp maybe_collect_followers(%{followers: nil}, state, _ctx), do: state
  defp maybe_collect_followers(_doc, state, %{crawl_followers: false}), do: state

  defp maybe_collect_followers(%{id: actor_id, followers: followers_url}, state, ctx) do
    case fetch_collection_politely(followers_url, ctx) do
      {:ok, followers} ->
        Enum.reduce(followers, state, fn follower_ap_id, acc ->
          case ctx.store.insert_follow(follower_ap_id, actor_id) do
            :ok -> %{acc | follows: acc.follows + 1}
            {:error, _} -> acc
          end
        end)

      _ ->
        state
    end
  end

  defp maybe_set_seed_circle(ap_id, 0, %{seed_circle: circle, store: store})
       when is_binary(ap_id) and is_integer(circle) and circle >= 0 do
    if Code.ensure_loaded?(store) and function_exported?(store, :set_crawl_circle, 2) do
      _ = store.set_crawl_circle(ap_id, circle)
    end

    :ok
  end

  defp maybe_set_seed_circle(_ap_id, _depth, _ctx), do: :ok

  defp maybe_collect_outbox(%{outbox: nil}, _depth, state, _ctx), do: state
  defp maybe_collect_outbox(_doc, _depth, state, %{crawl_outbox: false}), do: state

  defp maybe_collect_outbox(%{id: actor_id, outbox: outbox_url}, depth, state, ctx) do
    if Code.ensure_loaded?(ctx.client) and function_exported?(ctx.client, :fetch_outbox, 2) and
         Code.ensure_loaded?(ctx.store) and function_exported?(ctx.store, :upsert_post, 2) do
      case gate_collection_url(outbox_url, ctx) do
        :ok ->
          opts =
            ctx.client_opts
            |> Keyword.put(:before_page, &gate_collection_url(&1, ctx))
            |> Keyword.put_new(:max_pages, 6)
            |> Keyword.put_new(:max_posts, 100)

          case ctx.client.fetch_outbox(outbox_url, opts) do
            {:ok, posts} when posts != [] ->
              Enum.each(posts, fn post ->
                langs =
                  case AmicNlp.Language.detect(post.text) do
                    {:ok, lang, _} -> [lang]
                    _ -> []
                  end

                topics =
                  AmicNlp.Content.extract_terms(post.text,
                    hashtags: Map.get(post, :hashtags, [])
                  )

                ctx.store.upsert_post(actor_id, %{
                  ap_id: post.ap_id,
                  published_at: post.published_at,
                  langs: langs,
                  topics: topics,
                  text: post.text
                })
              end)

              extra_topics =
                case AmicCrawl.ContentSummary.maybe_summarise(actor_id, posts, store: ctx.store) do
                  {:ok, %{topics: llm_topics}} -> llm_topics
                  {:cached, %{topics: llm_topics}} -> llm_topics
                  _ -> []
                end

              maybe_enqueue_profile(actor_id, extra_topics)
              state

            _ ->
              state
          end

        {:error, :rate_limited} ->
          # Outbox fetch was throttled right after fetching the actor doc on
          # the same host: hand off to ProfileActor so it retries politely
          # instead of silently leaving the actor unprofiled.
          priority =
            if is_integer(ctx.seed_circle), do: min(ctx.seed_circle + depth, 8), else: 2

          maybe_enqueue_profile_actor(actor_id, outbox_url, priority)
          state

        _ ->
          state
      end
    else
      state
    end
  end

  defp maybe_enqueue_profile_actor(ap_id, outbox_url, priority) do
    if Application.get_env(:amic_crawl, :start_oban, true) do
      Oban.insert(
        AmicCrawl.Worker.ProfileActor.new_job(ap_id, outbox_url: outbox_url, priority: priority)
      )
    end
  rescue
    _ -> :ok
  end

  defp maybe_enqueue_profile(ap_id, extra_topics) do
    if Application.get_env(:amic_crawl, :start_oban, true) do
      Oban.insert(AmicCrawl.Worker.BuildProfile.new_job(ap_id, extra_topics: extra_topics))
    end
  rescue
    _ -> :ok
  end

  defp resolve_deferred(url, ctx) do
    if ctx.persist_deferred and can_resolve?(ctx.store) do
      ctx.store.resolve_url(url, ctx.seed)
    end

    :ok
  end

  defp can_resume?(store) do
    Code.ensure_loaded?(store) and function_exported?(store, :due_urls, 2)
  end

  defp can_resolve?(store) do
    Code.ensure_loaded?(store) and function_exported?(store, :resolve_url, 2)
  end

  defp collect_follows(doc, depth, frontier, state, ctx, url) do
    case fetch_follows(doc, ctx) do
      {:ok, targets} ->
        state = persist_follows(doc.id, targets, state, ctx)
        mark_follows_crawled(doc.id, ctx)
        {:ok, Frontier.push(frontier, targets, depth), state}

      {:error, :rate_limited} ->
        # Surface this so the pass stops rather than silently continuing.
        {:rate_limited, doc.id}

      {:error, reason} ->
        if terminal_follow_error?(reason) do
          mark_follows_crawled(doc.id, ctx)
        end

        Logger.warning("amic: could not fetch follows for #{url}: #{inspect(reason)}")
        {:ok, frontier, state}
    end
  end

  defp terminal_follow_error?(:robots_disallowed), do: true

  defp terminal_follow_error?({:http_status, status}) when status in [401, 403, 404, 410],
    do: true

  defp terminal_follow_error?(_), do: false

  defp mark_follows_crawled(ap_id, ctx) do
    if is_binary(ap_id) and Code.ensure_loaded?(ctx.store) and
         function_exported?(ctx.store, :mark_follows_crawled, 1) do
      _ = ctx.store.mark_follows_crawled(ap_id)
    end

    :ok
  end

  defp fetch_follows(%{following: nil}, _ctx), do: {:ok, []}

  defp fetch_follows(%{following: following_url}, ctx) do
    fetch_collection_politely(following_url, ctx)
  end

  defp fetch_collection_politely(collection_url, ctx) do
    case gate_collection_url(collection_url, ctx) do
      :ok ->
        opts = Keyword.put(ctx.client_opts, :before_page, &gate_collection_url(&1, ctx))
        ctx.client.fetch_collection(collection_url, opts)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp gate_collection_url(url, ctx) do
    host = Frontier.host_of(url)

    cond do
      not permitted?(url, ctx) ->
        {:error, :robots_disallowed}

      not within_budget?(host, ctx) ->
        {:error, :budget_exhausted}

      true ->
        case RateLimiter.acquire(host, server: ctx.limiter) do
          {:error, :rate_limited, _} -> {:error, :rate_limited}
          :ok -> :ok
        end
    end
  end

  defp persist_actor(doc, state, ctx) do
    case ctx.store.upsert_actor(doc) do
      :ok ->
        %{state | actors: state.actors + 1}

      {:error, reason} ->
        Logger.warning("amic: could not persist actor #{doc.id}: #{inspect(reason)}")
        state
    end
  end

  defp persist_follows(_follower_ap_id, [], state, _ctx), do: state

  defp persist_follows(follower_ap_id, targets, state, ctx) do
    Enum.reduce(targets, state, fn target, acc ->
      case ctx.store.insert_follow(follower_ap_id, target) do
        :ok -> %{acc | follows: acc.follows + 1}
        {:error, _} -> acc
      end
    end)
  end
end
