defmodule AmicApi.SeedCrawl do
  @moduledoc """
  Batch seed-list feeder for queueing Fediverse actors to be crawled and indexed
  for future suggestions.

  Accepts any mix of canonical ActivityPub URLs, profile URLs (`/@user`,
  `/users/user`, `/u/user`, `/c/comm`, etc.), cross-instance profile URLs, or
  Fediverse handles (`@alice@mastodon.social`, `alice@mastodon.social`,
  `!elixir@lemmy.world`). Blank lines and `#` comment lines are ignored.

  Every entry goes through `AmicApi.AutoCrawl.maybe_enqueue/2`, so SSRF guards,
  opt-out checks, daily host budgets, and Oban uniqueness are always enforced.
  """

  alias AmicApi.AutoCrawl

  @default_max_depth 2
  @default_max_actors 100
  @max_batch_size 500

  @type summary :: %{
          total: non_neg_integer(),
          queued: [String.t()],
          skipped: [String.t()]
        }

  @doc """
  Parse a newline- or comma-separated text blob (or list of strings) into a
  deduplicated list of raw actor identifiers.
  """
  @spec parse_list(String.t() | [String.t()]) :: [String.t()]
  def parse_list(input) when is_binary(input) do
    input
    |> String.split(~r/\r?\n/)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
    |> Enum.flat_map(&String.split(&1, ~r/[,;\s]+/, trim: true))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.take(@max_batch_size)
  end

  def parse_list(list) when is_list(list) do
    list
    |> Enum.filter(&is_binary/1)
    |> Enum.flat_map(&parse_list/1)
    |> Enum.uniq()
    |> Enum.take(@max_batch_size)
  end

  def parse_list(_), do: []

  @doc """
  Enqueue all valid actors in `input` (string or list of strings) for polite
  crawling.

  ## Options

    * `:max_depth` — crawl depth per seed (default `#{@default_max_depth}`, clamped to `1..3`)
    * `:max_actors` — max actors per seed (default `#{@default_max_actors}`, clamped to `1..500`)
    * `:inserter` — injectable Oban inserter function for tests
  """
  @spec enqueue_all(String.t() | [String.t()], keyword()) :: summary()
  def enqueue_all(input, opts \\ []) do
    items = parse_list(input)
    max_depth = opts |> Keyword.get(:max_depth, @default_max_depth) |> clamp(1, 3)
    max_actors = opts |> Keyword.get(:max_actors, @default_max_actors) |> clamp(1, 500)

    enqueue_opts =
      opts
      |> Keyword.take([:inserter, :require_https])
      |> Keyword.merge(enabled: true, max_depth: max_depth, max_actors: max_actors)

    {queued, skipped} =
      Enum.reduce(items, {[], []}, fn raw, {q_acc, s_acc} ->
        case AutoCrawl.maybe_enqueue(raw, enqueue_opts) do
          {:queued, url} -> {[url | q_acc], s_acc}
          :skipped -> {q_acc, [raw | s_acc]}
        end
      end)

    %{
      total: length(items),
      queued: queued |> Enum.reverse() |> Enum.uniq(),
      skipped: Enum.reverse(skipped)
    }
  end

  @doc """
  Read a seed list file (one actor URL or handle per line) and enqueue all
  entries. Usable directly from a production Mix release:

      /opt/amic/current/bin/amic eval 'AmicApi.SeedCrawl.enqueue_file("/path/to/seeds.txt")'
  """
  @spec enqueue_file(String.t(), keyword()) :: {:ok, summary()} | {:error, File.posix()}
  def enqueue_file(path, opts \\ []) when is_binary(path) do
    case File.read(path) do
      {:ok, content} -> {:ok, enqueue_all(content, opts)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp clamp(val, min_v, max_v) when is_integer(val), do: val |> max(min_v) |> min(max_v)

  defp clamp(val, min_v, max_v) when is_binary(val) do
    case Integer.parse(val) do
      {n, ""} -> clamp(n, min_v, max_v)
      _ -> min_v
    end
  end

  defp clamp(_, min_v, _max_v), do: min_v
end
