defmodule AmicNlp.Embedder do
  @moduledoc """
  Behaviour for turning text into a topic vector.

  This is the swap point for a real embedding model. Phase 2 ships
  `AmicNlp.Topic` (lexicon-based), which needs no external dependencies. A
  future implementation could call a local model via a Rust NIF or an HTTP
  service, and nothing outside this behaviour would change.

  ## Contract

  Implementations must be **deterministic**: the same text must always produce
  the same vector. The ranking engine's reproducibility guarantee depends on it.
  """

  @type vector :: %{String.t() => float()}

  @doc "Extract a normalised topic vector from text."
  @callback embed(String.t()) :: vector()

  @doc "Cosine similarity between two vectors, in `0.0..1.0`."
  @callback similarity(vector(), vector()) :: float()
end
