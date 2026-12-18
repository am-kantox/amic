defmodule AmicCore.Request do
  @moduledoc """
  A suggestion request, as defined by FEP-7e9f.

  This is the explicit way to ask Amic for suggestions: *a person of interest, a
  set of languages, and a set of subjects*.

  ## Why a struct rather than keywords

  The request is a wire format defined by a specification. Modelling it as a
  struct with a validating constructor means the rest of Amic never has to
  re-check that `languages` is a list of valid BCP 47 tags, and a malformed
  request fails at the boundary rather than deep inside ranking.

  ## Example

      iex> {:ok, req} = AmicCore.Request.new(
      ...>   person_of_interest: "https://mastodon.example/users/alice",
      ...>   languages: ["ca", "en"],
      ...>   subjects: ["rust"]
      ...> )
      iex> req.limit
      10

  See `docs/fep/fep-7e9f.md` for the normative definition.
  """

  @default_limit 10
  @max_limit 100

  @enforce_keys [:person_of_interest]
  defstruct person_of_interest: nil,
            languages: [],
            subjects: [],
            exclude_blocked: true,
            limit: @default_limit

  @type t :: %__MODULE__{
          person_of_interest: String.t(),
          languages: [String.t()],
          subjects: [String.t()],
          exclude_blocked: boolean(),
          limit: pos_integer()
        }

  @doc """
  Build a validated request.

  ## Options

    * `:person_of_interest` — required, the actor to suggest for
    * `:languages` — BCP 47 tags; invalid tags are dropped, not rejected
    * `:subjects` — free-form lowercase terms; unknown terms are kept
    * `:exclude_blocked` — default `true`
    * `:limit` — default `#{@default_limit}`, clamped to `#{@max_limit}`

  Invalid language tags are dropped rather than raising, per the spec: a client
  sending one bad tag should still get suggestions.
  """
  @spec new(keyword() | map()) :: {:ok, t()} | {:error, term()}
  def new(attrs) when is_list(attrs), do: new(Map.new(attrs))

  def new(%{} = attrs) do
    with {:ok, poi} <- fetch_person_of_interest(attrs) do
      {:ok,
       %__MODULE__{
         person_of_interest: poi,
         languages: normalise_languages(Map.get(attrs, :languages, [])),
         subjects: normalise_subjects(Map.get(attrs, :subjects, [])),
         exclude_blocked: Map.get(attrs, :exclude_blocked, true) != false,
         limit: normalise_limit(Map.get(attrs, :limit))
       }}
    end
  end

  defp fetch_person_of_interest(attrs) do
    case Map.get(attrs, :person_of_interest) do
      nil ->
        {:error, :missing_person_of_interest}

      id when is_binary(id) ->
        case String.trim(id) do
          "" -> {:error, :missing_person_of_interest}
          trimmed -> {:ok, trimmed}
        end

      _ ->
        {:error, :invalid_person_of_interest}
    end
  end

  @doc """
  Keep only well-formed BCP 47-looking tags, lowercased and deduplicated.

  The check is deliberately lenient — a full BCP 47 parser is out of proportion
  here, and rejecting a tag we could have used is worse than accepting one we
  treat as opaque.
  """
  @spec normalise_languages(term()) :: [String.t()]
  def normalise_languages(languages) when is_list(languages) do
    normalised =
      for lang when is_binary(lang) <- languages,
          tag = String.downcase(String.trim(lang)),
          valid_language_tag?(tag) do
        tag
      end

    Enum.uniq(normalised)
  end

  def normalise_languages(_), do: []

  @doc """
  Normalise subject terms: lowercase, trimmed, deduplicated, blanks dropped.
  """
  @spec normalise_subjects(term()) :: [String.t()]
  def normalise_subjects(subjects) when is_list(subjects) do
    normalised =
      for subject when is_binary(subject) <- subjects,
          term = subject |> String.trim() |> String.downcase(),
          term != "" do
        term
      end

    Enum.uniq(normalised)
  end

  def normalise_subjects(_), do: []

  # Loose BCP 47 shape: 2-3 letter primary subtag, optional subtags after "-".
  defp valid_language_tag?(tag), do: Regex.match?(~r/^[a-z]{2,3}(-[a-z0-9]{1,8})*$/, tag)

  defp normalise_limit(nil), do: @default_limit
  defp normalise_limit(n) when is_integer(n) and n > 0, do: min(n, @max_limit)
  defp normalise_limit(_), do: @default_limit

  @doc "The maximum accepted `:limit` value."
  @spec max_limit() :: pos_integer()
  def max_limit, do: @max_limit

  @doc """
  Convert to the JSON-LD shape defined by FEP-7e9f.

  Only non-empty optional fields are emitted, so a minimal request stays
  minimal on the wire.
  """
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = req) do
    %{
      "type" => "amic:SuggestionRequest",
      "personOfInterest" => req.person_of_interest,
      "excludeBlocked" => req.exclude_blocked,
      "limit" => req.limit
    }
    |> put_unless_empty("languages", req.languages)
    |> put_unless_empty("subjects", req.subjects)
  end

  defp put_unless_empty(map, _key, []), do: map
  defp put_unless_empty(map, key, value), do: Map.put(map, key, value)

  @doc """
  Parse a FEP-7e9f `amic:SuggestionRequest` object.

  Unknown properties are ignored, per the spec's forward-compatibility rule.
  """
  @valid_types [
    "amic:SuggestionRequest",
    "SuggestionRequest",
    "https://w3id.org/fep/7e9f#SuggestionRequest"
  ]

  @spec from_map(map()) :: {:ok, t()} | {:error, term()}
  def from_map(%{"type" => type} = map) when type in @valid_types do
    new(%{
      person_of_interest: Map.get(map, "personOfInterest"),
      languages: Map.get(map, "languages", []),
      subjects: Map.get(map, "subjects", []),
      exclude_blocked: Map.get(map, "excludeBlocked", true),
      limit: Map.get(map, "limit")
    })
  end

  def from_map(%{"type" => other}), do: {:error, {:unexpected_type, other}}
  def from_map(_), do: {:error, :missing_type}
end
