defmodule AmicApi.MixProject do
  use Mix.Project

  def project do
    [
      app: :amic_api,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :inets],
      mod: {AmicApi.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:amic_core, in_umbrella: true},
      {:amic_nlp, in_umbrella: true},
      {:amic_activitypub, in_umbrella: true},
      {:amic_crawl, in_umbrella: true},
      {:amic_store, in_umbrella: true},
      {:jason, "~> 1.4"},
      {:plug, "~> 1.16"},
      {:bandit, "~> 1.6"}
    ]
  end
end
