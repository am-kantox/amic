defmodule AmicCrawl.ContentSummary do
  @moduledoc """
  Optional LLM-powered summarisation of an actor's recent public posts.

  When `AmicNlp.Llm.available?()` is `false` (the default when no API key is
  configured), `maybe_summarise/3` is a fast no-op returning `{:skipped, []}`.
  When configured (e.g. DeepSeek via `DEEPSEEK_API_KEY` or `AMIC_LLM_API_KEY`),
  it sends a mention-free, URL-free excerpt of up to 40 recent posts once per
  crawl, persists the concise one-sentence summary on `actors.content_summary`,
  and returns the LLM's clean topic tags so `BuildProfile` can blend them into
  `actor_topics`.

  Provider errors are logged and swallowed so an LLM outage never breaks a crawl.
  """

  alias AmicCrawl.Store.Ecto, as: EctoStore
  alias AmicNlp.{Content, Llm}

  require Logger

  @min_excerpt_chars 40

  @doc """
  Summarise `posts` for `ap_id` if an LLM is configured.

  Returns `{:ok, %{summary: String.t(), topics: [String.t()]}}`, `{:skipped, []}`,
  or `{:error, reason}`.
  """
  @spec maybe_summarise(String.t(), [map() | String.t()], keyword()) ::
          {:ok, %{summary: String.t(), topics: [String.t()]}}
          | {:skipped, []}
          | {:error, term()}
  def maybe_summarise(ap_id, posts, opts \\ []) when is_binary(ap_id) and is_list(posts) do
    store = Keyword.get(opts, :store, EctoStore)
    llm_opts = Keyword.get(opts, :llm_opts, [])

    cond do
      not Llm.available?() ->
        {:skipped, []}

      posts == [] ->
        {:skipped, []}

      true ->
        excerpt = Content.clean_excerpt(posts)

        if String.length(excerpt) < @min_excerpt_chars do
          {:skipped, []}
        else
          case Llm.summarise_profile(excerpt, llm_opts) do
            {:ok, %{summary: summary} = result} ->
              persist_summary(store, ap_id, summary)
              {:ok, result}

            {:error, reason} ->
              Logger.warning("amic: LLM profile summary failed for #{ap_id}: #{inspect(reason)}")
              {:error, reason}
          end
        end
    end
  end

  defp persist_summary(store, ap_id, summary) do
    if Code.ensure_loaded?(store) and function_exported?(store, :update_content_summary, 2) do
      _ = store.update_content_summary(ap_id, summary)
    end

    :ok
  end
end
