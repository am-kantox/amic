defmodule AmicCore.Suggestion do
  @moduledoc """
  A suggestion response, as defined by FEP-7e9f.

  Carries the suggested actors, a confidence in `0.0..1.0`, and human-readable
  reasons. The reasons are the point: a suggestion without a reason is a
  black box, and the spec requires at least one.

  ## Invariants enforced here

    * `orderedItems` is sorted by descending confidence
    * `totalItems` equals the item count
    * every suggestion has a non-empty reason list
    * confidence is within `0.0..1.0`
    * no more than `:max_per_instance` suggestions share an instance

  The per-instance cap is a SHOULD in the spec, enforced here because the
  failure it prevents — results collapsing into "the local instance" — is the
  most common way a recommender becomes useless.
  """

  @default_max_per_instance 3

  defmodule Item do
    @moduledoc "One suggestion."
    @enforce_keys [:actor, :confidence, :reasons]
    defstruct actor: nil, confidence: 0.0, reasons: []

    @type t :: %__MODULE__{
            actor: String.t(),
            confidence: float(),
            reasons: [String.t()]
          }
  end

  defstruct id: nil,
            person_of_interest: nil,
            aggregator: nil,
            items: []

  @type t :: %__MODULE__{
          id: String.t() | nil,
          person_of_interest: String.t(),
          aggregator: String.t() | nil,
          items: [Item.t()]
        }

  @doc """
  Build a suggestion collection from ranked results.

  Takes `[{actor_id, score, reasons}]` as produced by `AmicCore.Score.rerank/4`
  and normalises scores into `0.0..1.0` confidence.

  ## Options

    * `:id` — the collection id
    * `:aggregator` — the aggregator actor id
    * `:max_per_instance` — default `#{@default_max_per_instance}`
  """
  @spec new(String.t(), [{String.t(), float(), [String.t()]}], keyword()) :: t()
  def new(person_of_interest, ranked, opts \\ []) do
    max_per_instance = Keyword.get(opts, :max_per_instance, @default_max_per_instance)
    limit = Keyword.get(opts, :limit)

    items =
      ranked
      |> normalise_confidence()
      |> Enum.map(fn {actor, confidence, reasons} ->
        %Item{actor: actor, confidence: confidence, reasons: ensure_reasons(reasons)}
      end)
      |> Enum.sort_by(fn item -> {-item.confidence, item.actor} end)
      |> cap_per_instance(max_per_instance)
      |> maybe_take(limit)

    %__MODULE__{
      id: Keyword.get(opts, :id),
      person_of_interest: person_of_interest,
      aggregator: Keyword.get(opts, :aggregator),
      items: items
    }
  end

  defp ensure_reasons(reasons) when is_list(reasons) do
    case Enum.filter(reasons, &(is_binary(&1) and String.trim(&1) != "")) do
      [] -> ["connected through people you follow"]
      valid -> valid
    end
  end

  defp ensure_reasons(_), do: ["connected through people you follow"]

  defp maybe_take(items, nil), do: items
  defp maybe_take(items, limit) when is_integer(limit), do: Enum.take(items, max(limit, 0))

  # Map raw scores onto 0.0..1.0. A negative top score (possible when popularity
  # dampening outweighs every positive signal) collapses to 0.0 rather than
  # producing a negative confidence, which the spec forbids.
  defp normalise_confidence([]), do: []

  defp normalise_confidence(ranked) do
    top = ranked |> Enum.map(fn {_, score, _} -> score end) |> Enum.max()
    bottom = ranked |> Enum.map(fn {_, score, _} -> score end) |> Enum.min()
    span = top - bottom

    Enum.map(ranked, fn {actor, score, reasons} ->
      confidence =
        cond do
          top <= 0.0 -> 0.0
          span <= 0.0 -> 1.0
          true -> clamp((score - bottom) / span)
        end

      {actor, confidence, reasons}
    end)
  end

  defp clamp(value), do: value |> max(0.0) |> min(1.0)

  defp cap_per_instance(items, max_per_instance) do
    {kept, _counts} =
      Enum.reduce(items, {[], %{}}, fn item, {acc, counts} ->
        case host_of(item.actor) do
          "unknown" ->
            {[item | acc], counts}

          host ->
            seen = Map.get(counts, host, 0)

            if seen < max_per_instance do
              {[item | acc], Map.put(counts, host, seen + 1)}
            else
              {acc, counts}
            end
        end
      end)

    Enum.reverse(kept)
  end

  @doc "Extract the instance host from an actor id."
  @spec host_of(String.t()) :: String.t()
  def host_of(actor_id) do
    case URI.parse(actor_id) do
      %URI{host: nil} -> "unknown"
      %URI{host: ""} -> "unknown"
      %URI{host: host} -> String.downcase(host)
    end
  end

  @doc """
  Convert to the JSON-LD shape defined by FEP-7e9f.
  """
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = coll) do
    %{
      "type" => "amic:SuggestionCollection",
      "personOfInterest" => coll.person_of_interest,
      "totalItems" => length(coll.items),
      "orderedItems" => Enum.map(coll.items, &item_to_map/1)
    }
    |> put_unless_nil("id", coll.id)
    |> put_unless_nil("attributedTo", coll.aggregator)
  end

  defp item_to_map(%Item{} = item) do
    %{
      "type" => "amic:Suggestion",
      "suggestion" => item.actor,
      "confidence" => Float.round(item.confidence * 1.0, 4),
      "reason" => item.reasons
    }
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  @doc """
  Parse a FEP-7e9f `amic:SuggestionCollection`.

  Used by clients consuming an aggregator's response.
  """
  @valid_collection_types [
    "amic:SuggestionCollection",
    "SuggestionCollection",
    "https://w3id.org/fep/7e9f#SuggestionCollection"
  ]

  @spec from_map(map()) :: {:ok, t()} | {:error, term()}
  def from_map(%{"type" => type} = map) when type in @valid_collection_types do
    items =
      map
      |> Map.get("orderedItems", [])
      |> Enum.map(fn item ->
        %Item{
          actor: item["suggestion"],
          confidence: item["confidence"] || 0.0,
          reasons: item["reason"] || []
        }
      end)

    {:ok,
     %__MODULE__{
       id: Map.get(map, "id"),
       person_of_interest: Map.get(map, "personOfInterest"),
       aggregator: Map.get(map, "attributedTo"),
       items: items
     }}
  end

  def from_map(%{"type" => other}), do: {:error, {:unexpected_type, other}}
  def from_map(_), do: {:error, :missing_type}
end
