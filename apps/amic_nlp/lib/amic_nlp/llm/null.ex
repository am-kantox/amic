defmodule AmicNlp.Llm.Null do
  @moduledoc """
  The default `AmicNlp.Llm` implementation: no LLM.

  Every callback returns `{:error, :not_configured}`. This is not a failure
  state — it is the honest answer that no model is available, and callers
  degrade gracefully rather than branching on configuration.

  Amic is fully functional with this implementation. The LLM adds grouping and
  analysis convenience, not capability.
  """

  @behaviour AmicNlp.Llm

  @impl true
  def group_subjects(_subjects, _opts), do: {:error, :not_configured}

  @impl true
  def summarise_group(_actors, _opts), do: {:error, :not_configured}

  @impl true
  def analyse_profile(_text, _opts), do: {:error, :not_configured}

  @impl true
  def summarise_profile(_text, _opts), do: {:error, :not_configured}

  @impl true
  def available?, do: false
end
