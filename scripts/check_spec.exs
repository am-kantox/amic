defmodule AmicSpecCheck do
  @moduledoc """
  Validates the JSON examples embedded in the FEP.

  A specification whose examples do not parse is worse than no specification:
  implementers copy the examples, not the prose. This script extracts every
  ```json block from the FEP and asserts it decodes, then checks the
  structural invariants the spec states in prose.

  Run with:

      mix run scripts/check_spec.exs
  """

  @fep "docs/fep/fep-7e9f.md"

  def run do
    blocks = extract_json_blocks(@fep)

    IO.puts("Found #{length(blocks)} JSON examples in #{@fep}\n")

    results =
      blocks
      |> Enum.with_index(1)
      |> Enum.map(fn {block, index} -> check_block(block, index) end)

    failures = Enum.reject(results, &(&1 == :ok))

    IO.puts("")

    case failures do
      [] ->
        IO.puts("#{length(blocks)}/#{length(blocks)} examples valid.")

      _ ->
        IO.puts("#{length(failures)} example(s) failed.")
        System.halt(1)
    end
  end

  defp extract_json_blocks(path) do
    path
    |> File.read!()
    |> then(&Regex.scan(~r/```json\n(.*?)```/s, &1))
    |> Enum.map(fn [_, body] -> String.trim(body) end)
  end

  defp check_block(block, index) do
    case Jason.decode(block) do
      {:ok, decoded} ->
        check_invariants(decoded, index)

      {:error, reason} ->
        IO.puts("  [#{index}] INVALID JSON: #{inspect(reason)}")
        :error
    end
  end

  # A bare context document: has @context but no type.
  defp check_invariants(%{"@context" => ctx} = obj, index)
       when (is_map(ctx) or is_list(ctx)) and not is_map_key(obj, "type") do
    terms =
      case ctx do
        map when is_map(map) -> map
        list when is_list(list) -> Enum.find(list, %{}, &is_map/1)
      end

    required = ~w(amic Aggregator SuggestionRequest SuggestionCollection Suggestion OptOut)

    missing = Enum.reject(required, &Map.has_key?(terms, &1))

    if missing == [] do
      IO.puts("  [#{index}] context OK (#{map_size(terms)} terms)")
      :ok
    else
      IO.puts("  [#{index}] context missing terms: #{inspect(missing)}")
      :error
    end
  end

  defp check_invariants(%{"type" => type} = obj, index) do
    case type do
      "amic:SuggestionCollection" -> check_collection(obj, index)
      "amic:Suggestion" -> check_suggestion(obj, index)
      "amic:SuggestionRequest" -> check_request(obj, index)
      "amic:OptOut" -> check_optout(obj, index)
      "Create" -> check_create(obj, index)
      "amic:Aggregator" -> check_aggregator(obj, index)
      other -> fail(index, "unexpected type #{inspect(other)}")
    end
  end

  defp check_invariants(_other, index), do: fail(index, "no type and not a context")

  defp check_aggregator(obj, index) do
    required = ~w(id inbox outbox followers publicKey)

    cond do
      # A partial excerpt (e.g. the versioning example) documents one property
      # and is not a complete actor document.
      map_size(obj) < 5 and not Enum.all?(required, &Map.has_key?(obj, &1)) ->
        IO.puts("  [#{index}] amic:Aggregator excerpt OK")
        :ok

      missing(obj, required) == [] ->
        IO.puts("  [#{index}] amic:Aggregator OK")
        :ok

      true ->
        fail(index, "aggregator missing #{inspect(missing(obj, required))}")
    end
  end

  defp check_request(obj, index) do
    cond do
      not Map.has_key?(obj, "personOfInterest") ->
        fail(index, "request missing personOfInterest")

      not is_list(Map.get(obj, "languages", [])) ->
        fail(index, "languages must be a list")

      not is_list(Map.get(obj, "subjects", [])) ->
        fail(index, "subjects must be a list")

      true ->
        IO.puts("  [#{index}] amic:SuggestionRequest OK")
        :ok
    end
  end

  defp check_collection(obj, index) do
    items = Map.get(obj, "orderedItems", [])
    total = Map.get(obj, "totalItems")

    cond do
      not is_list(items) ->
        fail(index, "orderedItems must be a list")

      total != length(items) ->
        fail(index, "totalItems #{inspect(total)} != #{length(items)} items")

      not sorted_by_confidence?(items) ->
        fail(index, "orderedItems not sorted by descending confidence")

      true ->
        IO.puts("  [#{index}] amic:SuggestionCollection OK (#{length(items)} items)")
        :ok
    end
  end

  defp check_suggestion(obj, index) do
    required = ~w(suggestion confidence reason)

    cond do
      missing(obj, required) != [] ->
        fail(index, "suggestion missing #{inspect(missing(obj, required))}")

      not is_number(obj["confidence"]) ->
        fail(index, "confidence must be a number")

      obj["confidence"] < 0.0 or obj["confidence"] > 1.0 ->
        fail(index, "confidence #{obj["confidence"]} outside 0.0..1.0")

      not is_list(obj["reason"]) or obj["reason"] == [] ->
        fail(index, "reason must be a non-empty list")

      true ->
        IO.puts("  [#{index}] amic:Suggestion OK")
        :ok
    end
  end

  defp check_optout(obj, index) do
    case missing(obj, ~w(actor)) do
      [] ->
        IO.puts("  [#{index}] amic:OptOut OK")
        :ok

      missing ->
        fail(index, "optout missing #{inspect(missing)}")
    end
  end

  defp check_create(obj, index) do
    case Map.get(obj, "object") do
      %{"type" => "amic:SuggestionRequest"} ->
        IO.puts("  [#{index}] Create(SuggestionRequest) OK")
        :ok

      %{"type" => "amic:OptOut"} ->
        IO.puts("  [#{index}] Create(OptOut) OK")
        :ok

      other ->
        fail(index, "Create wraps unexpected object #{inspect(other)}")
    end
  end

  defp sorted_by_confidence?(items) do
    confidences = Enum.map(items, & &1["confidence"])
    confidences == Enum.sort(confidences, :desc)
  end

  defp missing(obj, keys), do: Enum.reject(keys, &Map.has_key?(obj, &1))

  defp fail(index, message) do
    IO.puts("  [#{index}] FAILED: #{message}")
    :error
  end
end

AmicSpecCheck.run()
