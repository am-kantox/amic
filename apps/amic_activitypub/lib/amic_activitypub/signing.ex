defmodule AmicActivitypub.Signing do
  @moduledoc """
  The deployment's persistent HTTP-signing identity.

  The private key stays outside the release so application upgrades never
  replace it. Explicit client options override these defaults; setting
  `private_key: nil` deliberately requests an unsigned fetch.
  """

  @spec options() :: keyword()
  def options do
    case Application.get_env(:amic_activitypub, :signing, []) do
      [] ->
        []

      config ->
        [
          key_id: Keyword.fetch!(config, :key_id),
          private_key: File.read!(Keyword.fetch!(config, :private_key_path))
        ]
    end
  end

  @spec merge(keyword()) :: keyword()
  def merge(opts) do
    if Keyword.has_key?(opts, :private_key) do
      opts
    else
      Keyword.merge(options(), opts)
    end
  end
end
