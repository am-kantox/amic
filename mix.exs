defmodule Amic.MixProject do
  use Mix.Project

  def project do
    [
      apps_path: "apps",
      version: "0.1.0",
      start_permanent: Mix.env() == :prod,
      releases: [
        amic: [
          applications: [amic_api: :permanent, amic_crawl: :permanent, amic_store: :permanent],
          include_executables_for: [:unix],
          overlays: ["rel/overlays"]
        ]
      ],
      deps: deps()
    ]
  end

  # Dependencies listed here are available only for this
  # project and cannot be accessed from applications inside
  # the apps folder.
  #
  # Run "mix help deps" for examples and options.
  defp deps do
    []
  end
end
