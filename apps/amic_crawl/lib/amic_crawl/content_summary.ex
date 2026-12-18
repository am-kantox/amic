defmodule AmicCrawl.ContentSummary do
  @moduledoc """
  Optional LLM-powered summarisation of an actor's recent public posts.

  When `AmicNlp.Llm.available?()` is `false` (the default when no API key is
  configured), `maybe_summarise/3` is a fast no-op returning `{:skipped, []}`.
  When configured (e.g. DeepSeek via `DEEPSEEK_API_KEY` or `AMIC_LLM_API_KEY`),
  it sends a mention-free, URL-free excerpt of the actor's recent posts and
  persists the result on the actor row.

  ## Multi-language accounts

  Posts are grouped by language (see `AmicNlp.Content.clean_excerpt_by_lang/2`).
  Each language group with enough posts gets its own summary, written in that
  language, and the per-language map is persisted on `actors.summary_langs`.
  `actors.content_summary` keeps the dominant language's summary so existing
  readers (e.g. `AmicApi.PublicGraph.describe_inclination/4`) need no change.

  When only one language is present, exactly one summary is produced.

  ## Caching

  A summary is reused for seven days by default (configurable via
  `:summary_ttl_days` or `AMIC_SUMMARY_TTL_DAYS`). Within the TTL no LLM call is
  made at all — the persisted summary is returned as-is. After the TTL elapses
  the summary is regenerated. This keeps a busy graph from re-summarising the
  same account on every crawl.

  Provider errors are logged and swallowed so an LLM outage never breaks a crawl.
  """

  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicNlp.{Content, Llm}

  require Logger

  @min_excerpt_chars 40
  @default_ttl_days 7

  @doc """
  Summarise `posts` for `ap_id` if an LLM is configured.

  Returns one of:

    * `{:ok, %{summary: String.t(), topics: [String.t()], summaries: %{lang => String.t()}}}` —
      a fresh summary was generated and persisted
    * `{:cached, %{summary: String.t(), topics: [String.t()], summaries: %{lang => String.t()}}}` —
      a summary younger than the TTL was already persisted; no LLM call was made
    * `{:skipped, []}` — no LLM configured, no posts, or the excerpt was too short
    * `{:error, reason}` — the provider failed

  ## Options

    * `:store` — persistence module (default `AmicCrawl.Store.Ecto`)
    * `:llm_opts` — keyword passed through to the LLM adapter
    * `:summary_ttl_days` — cache lifetime in days (default `#{@default_ttl_days}`)
    * `:now` — reference timestamp for the TTL check (default `DateTime.utc_now/0`)
  """
  @spec maybe_summarise(String.t(), [map() | String.t()], keyword()) ::
          {:ok,
           %{summary: String.t(), topics: [String.t()], summaries: %{String.t() => String.t()}}}
          | {:cached,
             %{summary: String.t(), topics: [String.t()], summaries: %{String.t() => String.t()}}}
          | {:skipped, []}
          | {:error, term()}
  def maybe_summarise(ap_id, posts, opts \\ []) when is_binary(ap_id) and is_list(posts) do
    store = Keyword.get(opts, :store, EctoStore)

    cond do
      not Llm.available?() ->
        {:skipped, []}

      posts == [] ->
        {:skipped, []}

      true ->
        case cached_summary(store, ap_id, opts) do
          {:ok, cached} -> {:cached, cached}
          :miss -> summarise_and_persist(ap_id, posts, store, opts)
        end
    end
  end

  @doc """
  Whether `ap_id` has a summary younger than the TTL.

  Used by the graph backfill to decide which accounts still need summarising.
  Returns `false` when no summary exists, when it is stale, or when the store
  cannot be queried.
  """
  @spec summary_fresh?(String.t(), keyword()) :: boolean()
  def summary_fresh?(ap_id, opts \\ []) when is_binary(ap_id) do
    store = Keyword.get(opts, :store, EctoStore)

    match?({:ok, _}, cached_summary(store, ap_id, opts))
  end

  @doc """
  The configured summary TTL in days.
  """
  @spec ttl_days() :: pos_integer()
  def ttl_days do
    Application.get_env(:amic_crawl, :summary_ttl_days, @default_ttl_days)
  end

  # --- cache ----------------------------------------------------------------

  # A persisted summary younger than the TTL is returned without touching the
  # LLM. `summary_updated_at` is the cache timestamp; a nil timestamp means the
  # row predates the column (or was never summarised) and counts as a miss.
  defp cached_summary(store, ap_id, opts) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    ttl = Keyword.get(opts, :summary_ttl_days, ttl_days())

    with true <- function_exported?(store, :get_content_summary, 1),
         {:ok, %{summary: summary} = row} when is_binary(summary) and summary != "" <-
           store.get_content_summary(ap_id),
         true <- fresh?(row[:summary_updated_at], now, ttl) do
      {:ok, %{summary: summary, topics: [], summaries: row[:summaries] || %{}}}
    else
      _ -> :miss
    end
  rescue
    _ -> :miss
  end

  defp fresh?(%DateTime{} = updated_at, now, ttl_days) do
    DateTime.diff(now, updated_at, :second) < ttl_days * 86_400
  end

  defp fresh?(_updated_at, _now, _ttl_days), do: false

  # --- summarisation --------------------------------------------------------

  defp summarise_and_persist(ap_id, posts, store, opts) do
    llm_opts = Keyword.get(opts, :llm_opts, [])

    case Content.clean_excerpt_by_lang(posts) do
      groups when map_size(groups) == 0 ->
        summarise_whole(ap_id, posts, store, llm_opts)

      groups ->
        summarise_per_language(ap_id, groups, store, llm_opts)
    end
  end

  # Fallback when no language group reached the minimum post count: summarise
  # the whole excerpt in one pass, letting the model infer the language.
  defp summarise_whole(ap_id, posts, store, llm_opts) do
    excerpt = Content.clean_excerpt(posts)

    if String.length(excerpt) < @min_excerpt_chars do
      {:skipped, []}
    else
      case Llm.summarise_profile(excerpt, llm_opts) do
        {:ok, %{summary: summary} = result} ->
          persist_summary(store, ap_id, summary, %{})
          {:ok, Map.put(result, :summaries, %{})}

        {:error, reason} ->
          log_failure(ap_id, reason)
          {:error, reason}
      end
    end
  end

  defp summarise_per_language(ap_id, groups, store, llm_opts) do
    # `groups` comes from `clean_excerpt_by_lang/2`, which orders by descending
    # post count. `Map.keys/1` does not preserve that order, so the dominant
    # language is derived from the excerpt sizes instead — a longer excerpt
    # means more posts in that language.
    ordered = Enum.sort_by(groups, fn {lang, excerpt} -> {-String.length(excerpt), lang} end)

    results =
      Enum.map(ordered, fn {lang, excerpt} ->
        if String.length(excerpt) < @min_excerpt_chars do
          {lang, :skipped}
        else
          case Llm.summarise_profile(excerpt, Keyword.put(llm_opts, :lang, lang)) do
            {:ok, result} -> {lang, {:ok, result}}
            {:error, reason} -> {lang, {:error, reason}}
          end
        end
      end)

    successes =
      for {lang, {:ok, result}} <- results, into: %{} do
        {lang, result}
      end

    case successes do
      empty when map_size(empty) == 0 ->
        case Enum.find_value(results, fn
               {_lang, {:error, reason}} -> reason
               _ -> nil
             end) do
          nil ->
            {:skipped, []}

          reason ->
            log_failure(ap_id, reason)
            {:error, reason}
        end

      _ ->
        {dominant_lang, dominant} =
          ordered
          |> Enum.find_value(fn {lang, _excerpt} ->
            case Map.fetch(successes, lang) do
              {:ok, result} -> {lang, result}
              :error -> nil
            end
          end)

        summaries = Map.new(successes, fn {lang, result} -> {lang, result.summary} end)

        topics =
          successes
          |> Map.values()
          |> Enum.flat_map(& &1.topics)
          |> Enum.uniq()
          |> Enum.take(6)

        persist_summary(store, ap_id, dominant.summary, summaries)

        {:ok,
         %{
           summary: dominant.summary,
           topics: topics,
           summaries: summaries,
           dominant_lang: dominant_lang
         }}
    end
  end

  defp log_failure(ap_id, reason) do
    Logger.warning("amic: LLM profile summary failed for #{ap_id}: #{inspect(reason)}")
  end

  defp persist_summary(store, ap_id, summary, summaries) do
    if Code.ensure_loaded?(store) and function_exported?(store, :update_content_summary, 3) do
      _ = store.update_content_summary(ap_id, summary, summaries)
    end

    :ok
  end
end
