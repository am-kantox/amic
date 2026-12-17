defmodule Mix.Tasks.Amic.SeedCrawl do
  @shortdoc "Queue a list of Fediverse accounts to be crawled into the index"
  @moduledoc """
  Feeds a list of Fediverse actors (handles, profile URLs, or ActivityPub IDs)
  into the Oban crawl queue so they are indexed for future suggestions.

  ## Usage

      mix amic.seed_crawl --file seeds.txt [--depth 2] [--max-actors 100]
      mix amic.seed_crawl @alice@mastodon.social https://fosstodon.org/@kev
      cat seeds.txt | mix amic.seed_crawl --file -
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    {opts, positional, _invalid} =
      OptionParser.parse(args,
        strict: [file: :string, depth: :integer, max_actors: :integer]
      )

    Mix.Task.run("app.start")

    input =
      case Keyword.get(opts, :file) do
        "-" ->
          IO.read(:stdio, :eof)

        path when is_binary(path) ->
          File.read!(path)

        nil ->
          if positional == [] do
            Mix.raise(
              "Usage: mix amic.seed_crawl [--file PATH | -] [--depth N] [--max-actors N] [ACTOR ...]"
            )
          else
            positional
          end
      end

    crawl_opts =
      [
        max_depth: Keyword.get(opts, :depth, 2),
        max_actors: Keyword.get(opts, :max_actors, 100)
      ]

    summary = AmicApi.SeedCrawl.enqueue_all(input, crawl_opts)

    Mix.shell().info(
      "Seed crawl: queued #{length(summary.queued)} of #{summary.total} " <>
        "(#{length(summary.skipped)} skipped)."
    )

    if summary.skipped != [] do
      Mix.shell().info("Skipped: #{Enum.join(summary.skipped, ", ")}")
    end
  end
end
