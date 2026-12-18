defmodule AmicNlp.Llm.OpenAi do
  @moduledoc """
  `AmicNlp.Llm` adapter for any OpenAI-compatible chat-completions endpoint.

  Works with OpenAI itself, Azure OpenAI, Ollama (`/v1/chat/completions`),
  llama.cpp server, vLLM, and most local inference servers — they share the
  same wire format, so one adapter covers the field.

  ## Configuration

      config :amic_nlp, :llm, AmicNlp.Llm.OpenAi
      config :amic_nlp, AmicNlp.Llm.OpenAi,
        base_url: "https://api.openai.com/v1",
        api_key: System.fetch_env!("OPENAI_API_KEY"),
        model: "gpt-4o-mini",
        timeout: 30_000

  For a local Ollama:

      config :amic_nlp, AmicNlp.Llm.OpenAi,
        base_url: "http://localhost:11434/v1",
        api_key: "ollama",
        model: "llama3.2"

  ## Failure handling

  Every callback returns `{:error, reason}` on any failure — network, HTTP
  status, malformed JSON, or an unparseable model response. It never raises,
  because a flaky provider must not take down a crawl.
  """

  @behaviour AmicNlp.Llm

  require Logger

  @default_base_url "https://api.openai.com/v1"
  @default_model "gpt-4o-mini"
  @default_timeout 30_000

  @impl true
  def available? do
    config()[:api_key] not in [nil, ""]
  end

  @impl true
  def group_subjects(subjects, opts \\ []) when is_list(subjects) do
    prompt = """
    Group these subject terms into coherent topic clusters.

    Subjects: #{Enum.join(subjects, ", ")}

    Reply with JSON only, no prose, in this exact shape:
    {"groups":[{"label":"short label","subjects":["term1","term2"],"description":"one sentence"}]}

    Rules:
    - every input subject must appear in exactly one group
    - labels are 1-3 lowercase words
    - do not invent subjects that are not in the input
    """

    with {:ok, content} <- complete(prompt, opts),
         {:ok, decoded} <- decode_json(content),
         {:ok, groups} <- parse_groups(decoded) do
      {:ok, groups}
    end
  end

  @impl true
  def summarise_group(actors, opts \\ []) when is_list(actors) do
    topics =
      actors
      |> Enum.flat_map(fn actor -> Map.get(actor, :topics, []) end)
      |> Enum.uniq()
      |> Enum.join(", ")

    prompt = """
    In one sentence, describe what these #{length(actors)} accounts have in common.
    Their combined subject terms: #{topics}

    Reply with the sentence only, no preamble.
    """

    with {:ok, content} <- complete(prompt, opts) do
      {:ok, String.trim(content)}
    end
  end

  @impl true
  def analyse_profile(text, opts \\ []) when is_binary(text) do
    prompt = """
    List the subjects this text is about, as lowercase terms.

    Text: #{String.slice(text, 0, 2_000)}

    Reply with JSON only: {"subjects":["term1","term2"]}
    Maximum 5 subjects, each 1-3 words.
    """

    with {:ok, content} <- complete(prompt, opts),
         {:ok, decoded} <- decode_json(content),
         {:ok, subjects} <- parse_subjects(decoded) do
      {:ok, subjects}
    end
  end

  @impl true
  def summarise_profile(text, opts \\ []) when is_binary(text) do
    lang = Keyword.get(opts, :lang)

    prompt = """
    You analyse public Fediverse posts to describe what an account mainly posts about.

    Posts (may be in any language):
    #{String.slice(text, 0, 6_000)}

    Reply with JSON only, no prose, in this exact shape:
    {"summary":"A summary of 200 to 300 words describing what this account posts about, its main topics, interests, and recurring themes.","topics":["topic1","topic2","topic3"]}

    Rules:
    - summary: write 200-300 words (not characters) as 2-4 plain sentences or short paragraphs
    - write the summary in the SAME language as the posts above#{lang_clause(lang)}
    - describe the account's main topics and interests, and name recurring themes concretely
    - topics: 3 to 6 clean, lowercase, 1-2 word English topic labels (e.g. "linux", "rust", "photography", "geopolitics", "indie games")
    - never include usernames, @handles, URLs, or generic filler words
    - be factual and neutral; if posts are mostly casual everyday chatter, say so plainly
    """

    with {:ok, content} <- complete(prompt, opts),
         {:ok, decoded} <- decode_json(content),
         {:ok, parsed} <- parse_profile_summary(decoded) do
      {:ok, parsed}
    end
  end

  # When the caller knows the language (e.g. one group of a multi-language
  # account), name it explicitly so the model does not fall back to English.
  defp lang_clause(nil), do: ""
  defp lang_clause(lang) when is_binary(lang) and lang != "", do: " (the posts are in #{lang})"
  defp lang_clause(_), do: ""

  # --- transport ------------------------------------------------------------

  defp complete(prompt, opts) do
    body = %{
      model: Keyword.get(opts, :model, config()[:model] || @default_model),
      messages: [%{role: "user", content: prompt}],
      temperature: 0
    }

    case post(body, opts) do
      {:ok, %{"choices" => [%{"message" => %{"content" => content}} | _]}} ->
        {:ok, content}

      {:ok, other} ->
        {:error, {:unexpected_response, other}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # `:http_client` may be a module exposing `post/2` or a function of arity 2.
  # Both are convenient in tests; modules are the more idiomatic test double.
  defp post(body, opts) do
    case Keyword.get(opts, :http_client) do
      nil -> default_post(body, opts)
      fun when is_function(fun, 2) -> fun.(body, opts)
      mod when is_atom(mod) -> mod.post(body, opts)
    end
  end

  defp default_post(body, _opts) do
    cfg = config()
    url = "#{cfg[:base_url] || @default_base_url}/chat/completions"

    headers =
      [{"content-type", "application/json"}]
      |> maybe_auth(cfg[:api_key])

    case Req.post(url,
           json: body,
           headers: headers,
           receive_timeout: cfg[:timeout] || @default_timeout,
           retry: false
         ) do
      {:ok, %Req.Response{status: status, body: response}} when status in 200..299 ->
        {:ok, response}

      {:ok, %Req.Response{status: status, body: response}} ->
        Logger.warning("amic: LLM returned #{status}")
        {:error, {:http_status, status, response}}

      {:error, reason} ->
        {:error, {:http_error, reason}}
    end
  end

  defp maybe_auth(headers, nil), do: headers
  defp maybe_auth(headers, ""), do: headers
  defp maybe_auth(headers, key), do: [{"authorization", "Bearer #{key}"} | headers]

  # --- parsing --------------------------------------------------------------

  defp decode_json(content) when is_binary(content) do
    # Models often wrap JSON in a fenced code block despite instructions.
    cleaned =
      content
      |> String.trim()
      |> String.replace(~r/^```(?:json)?\s*/i, "")
      |> String.replace(~r/\s*```$/, "")

    case Jason.decode(cleaned) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, reason} -> {:error, {:invalid_json, reason}}
    end
  end

  defp decode_json(_), do: {:error, :invalid_content}

  defp parse_groups(%{"groups" => groups}) when is_list(groups) do
    parsed =
      Enum.map(groups, fn group ->
        %{
          label: to_string(Map.get(group, "label", "ungrouped")),
          subjects: normalise_list(Map.get(group, "subjects", [])),
          description: Map.get(group, "description")
        }
      end)

    {:ok, parsed}
  end

  defp parse_groups(_), do: {:error, :missing_groups}

  defp parse_subjects(%{"subjects" => subjects}) when is_list(subjects) do
    {:ok, normalise_list(subjects)}
  end

  defp parse_subjects(_), do: {:error, :missing_subjects}

  # Summaries are now multi-sentence (200-300 words), so the cap is generous:
  # 2_500 characters leaves headroom for languages whose words are longer
  # (e.g. Russian, German) without letting a runaway model response through.
  @max_summary_chars 2_500

  defp parse_profile_summary(%{"summary" => summary, "topics" => topics})
       when is_binary(summary) and is_list(topics) do
    clean_summary =
      summary
      |> String.trim()
      |> String.replace(~r/\s+/, " ")
      |> String.slice(0, @max_summary_chars)

    clean_topics =
      topics
      |> normalise_list()
      |> Enum.reject(&(String.length(&1) > 40))
      |> Enum.take(6)

    if clean_summary == "" do
      {:error, :empty_summary}
    else
      {:ok, %{summary: clean_summary, topics: clean_topics}}
    end
  end

  defp parse_profile_summary(_), do: {:error, :invalid_profile_summary}

  defp normalise_list(list) do
    list
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp config, do: Application.get_env(:amic_nlp, __MODULE__, [])
end
