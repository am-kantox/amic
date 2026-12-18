defmodule AmicCrawl.Robots do
  @moduledoc """
  `robots.txt` fetching, caching, and evaluation.

  Amic fetches public ActivityPub documents, which `robots.txt` does not
  formally govern. It honours `robots.txt` anyway: an instance operator who has
  written "do not crawl me" has expressed a wish, and a crawler that ignores it
  because the letter of a protocol permits it is exactly the kind of crawler
  Amic exists not to be.

  ## Parsing

  Implements the subset of RFC 9309 that matters in practice:

    * `User-agent`, `Allow`, `Disallow`, `Crawl-delay`
    * group selection by longest matching user-agent token
    * longest-match wins between `Allow` and `Disallow`
    * `*` and `$` wildcards in paths

  ## Failure policy

  A missing `robots.txt` (404) means **allow** — that is the convention, and
  treating absence as prohibition would make most of the Fediverse uncrawlable.

  A `5xx` or network error means **deny**. This is the opposite of the 404 case
  on purpose: if a server is unwell enough to fail, the polite response is to
  back off rather than to assume permission.
  """

  @type rule :: %{allow: boolean(), path: String.t()}
  @type group :: %{agents: [String.t()], rules: [rule()], crawl_delay: float() | nil}
  @type t :: %{groups: [group()]}

  @default_crawl_delay 1.0
  @max_crawl_delay 60.0

  @doc """
  Parse a `robots.txt` body.

  Returns a map with a `:groups` list. Malformed lines are skipped rather than
  aborting the parse: a partly-broken file should not make a site uncrawlable.
  """
  @spec parse(String.t()) :: t()
  def parse(body) when is_binary(body) do
    groups =
      body
      |> String.split(~r/\r?\n/)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
      |> Enum.map(&parse_line/1)
      |> Enum.reject(&is_nil/1)
      |> build_groups()

    %{groups: groups}
  end

  def parse(_), do: %{groups: []}

  defp parse_line(line) do
    case String.split(line, ":", parts: 2) do
      [field, value] ->
        key = field |> String.trim() |> String.downcase()
        value = String.trim(strip_comment(value))

        case key do
          "user-agent" -> {:agent, String.downcase(value)}
          "allow" -> {:rule, %{allow: true, path: value}}
          "disallow" -> {:rule, %{allow: false, path: value}}
          "crawl-delay" -> {:delay, parse_delay(value)}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp strip_comment(value) do
    case String.split(value, "#", parts: 2) do
      [before | _] -> before
      [] -> ""
    end
  end

  defp parse_delay(value) do
    case Float.parse(value) do
      {delay, _} when delay >= 0.0 -> delay
      _ -> nil
    end
  end

  # Consecutive User-agent lines before any rule share one group.
  defp build_groups(entries) do
    entries
    |> Enum.reduce([], fn
      {:agent, agent}, acc -> add_agent(acc, agent)
      {:rule, rule}, acc -> add_rule(acc, rule)
      {:delay, delay}, acc -> add_delay(acc, delay)
    end)
    |> Enum.reverse()
    |> Enum.map(&finalise/1)
    |> Enum.reject(fn g -> g.agents == [] end)
  end

  defp add_agent([%{rules: []} = current | rest], agent) do
    [%{current | agents: [agent | current.agents]} | rest]
  end

  defp add_agent(acc, agent) do
    [%{agents: [agent], rules: [], crawl_delay: nil} | acc]
  end

  defp add_rule([current | rest], rule), do: [%{current | rules: [rule | current.rules]} | rest]
  defp add_rule([], rule), do: [%{agents: [], rules: [rule], crawl_delay: nil}]

  defp add_delay([current | rest], delay), do: [%{current | crawl_delay: delay} | rest]
  defp add_delay([], _delay), do: []

  defp finalise(group) do
    %{group | agents: Enum.reverse(group.agents), rules: Enum.reverse(group.rules)}
  end

  @doc """
  Whether `path` may be fetched, given a parsed `robots.txt` and a user agent.

  Uses longest-match precedence: the most specific matching rule wins, and
  `Allow` beats `Disallow` on a tie, per RFC 9309.
  """
  @spec allowed?(t(), String.t(), String.t()) :: boolean()
  def allowed?(%{groups: groups}, user_agent, path) do
    case select_group(groups, user_agent) do
      nil ->
        true

      %{rules: rules} ->
        case matching_rules(rules, path) do
          [] ->
            true

          matches ->
            matches
            |> Enum.max_by(fn rule -> {String.length(rule.path), rule.allow} end)
            |> Map.fetch!(:allow)
        end
    end
  end

  @doc """
  The crawl delay in seconds for `user_agent`, clamped to a sane maximum.

  Returns `nil` when the file specifies none.
  """
  @spec crawl_delay(t(), String.t()) :: float() | nil
  def crawl_delay(%{groups: groups}, user_agent) do
    case select_group(groups, user_agent) do
      nil -> nil
      %{crawl_delay: nil} -> nil
      %{crawl_delay: delay} -> min(delay, @max_crawl_delay)
    end
  end

  @doc "The default crawl delay used when a file specifies none."
  @spec default_crawl_delay() :: float()
  def default_crawl_delay, do: @default_crawl_delay

  # Longest matching user-agent token wins; `*` is the fallback.
  defp select_group(groups, user_agent) do
    agent = String.downcase(user_agent)

    groups
    |> Enum.filter(fn group -> Enum.any?(group.agents, &agent_matches?(&1, agent)) end)
    |> case do
      [] -> nil
      matches -> Enum.max_by(matches, fn g -> longest_agent(g.agents, agent) end)
    end
  end

  defp agent_matches?("*", _agent), do: true
  defp agent_matches?(token, agent), do: String.contains?(agent, token)

  defp longest_agent(agents, agent) do
    lengths = for token <- agents, agent_matches?(token, agent), do: String.length(token)
    Enum.max(lengths, fn -> 0 end)
  end

  defp matching_rules(rules, path) do
    Enum.filter(rules, fn rule -> rule.path != "" and path_matches?(rule.path, path) end)
  end

  @doc """
  Whether a `robots.txt` path pattern matches a request path.

  Supports the `*` wildcard and a trailing `$` anchor.
  """
  @spec path_matches?(String.t(), String.t()) :: boolean()
  def path_matches?(pattern, path) do
    {pattern, anchored} =
      case String.ends_with?(pattern, "$") do
        true -> {String.trim_trailing(pattern, "$"), true}
        false -> {pattern, false}
      end

    regex =
      pattern
      |> Regex.escape()
      |> String.replace("\\*", ".*")

    regex = if anchored, do: "^" <> regex <> "$", else: "^" <> regex

    Regex.match?(Regex.compile!(regex), path)
  rescue
    _ -> false
  end

  @doc """
  Build the `robots.txt` URL for a host.
  """
  @spec url_for(String.t()) :: String.t()
  def url_for(host), do: "https://#{host}/robots.txt"

  @doc """
  Evaluate `robots.txt` for `url`, fetching and caching as needed.

  ## Options

    * `:http_client` — `(url -> {:ok, body} | {:ok, status} | {:error, reason})`
    * `:user_agent` — the token to match rules against

  Returns `{:ok, %{allowed: boolean(), crawl_delay: float() | nil}}`.
  """
  @spec check(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def check(url, opts \\ []) do
    user_agent = Keyword.get(opts, :user_agent, "amic")

    with {:ok, host} <- host_of(url),
         {:ok, body} <- fetch(host, opts) do
      parsed = parse(body)

      {:ok,
       %{
         allowed: allowed?(parsed, user_agent, path_of(url)),
         crawl_delay: crawl_delay(parsed, user_agent)
       }}
    end
  end

  @doc """
  Fetch a host's `robots.txt`, caching the result.

  Returns `{:ok, body}` where an empty body means "no restrictions".
  """
  @spec fetch(String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def fetch(host, opts \\ []) do
    http_client = Keyword.get(opts, :http_client, &default_fetch/1)

    case AmicCrawl.RobotsCache.fetch(host, http_client) do
      {:ok, body} -> {:ok, body}
      {:error, reason} -> {:error, reason}
    end
  end

  defp default_fetch(url) do
    headers = [{"user-agent", AmicActivitypub.Client.default_user_agent()}]

    case Req.get(url, headers: headers, redirect: true, retry: false, receive_timeout: 10_000) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 -> {:ok, body}
      # Absence means allow, per convention.
      {:ok, %Req.Response{status: 404}} -> {:ok, ""}
      {:ok, %Req.Response{status: 410}} -> {:ok, ""}
      # A server unwell enough to fail is not one to assume permission from.
      {:ok, %Req.Response{status: status}} -> {:error, {:http_status, status}}
      {:error, reason} -> {:error, {:http_error, reason}}
    end
  end

  defp host_of(url) do
    case URI.parse(url) do
      %URI{host: nil} -> {:error, :no_host}
      %URI{host: host} -> {:ok, host}
    end
  end

  defp path_of(url) do
    case URI.parse(url) do
      %URI{path: nil} -> "/"
      %URI{path: ""} -> "/"
      %URI{path: path} -> path
    end
  end
end
