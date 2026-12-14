defmodule AmicApi.Search do
  @moduledoc """
  Find actors by handle, username, or host.

  The GUI needs to turn a human handle (`@alice@mastodon.example`) into an
  ActivityPub id (`https://mastodon.example/users/alice`), and a person typing
  "alice" should get suggestions rather than a 404.

  ## Matching

  Deliberately simple and case-insensitive:

    * an exact `ap_id` wins
    * a stored `preferred_username` prefix
    * a host match, so "fosstodon" surfaces that instance's actors

  ## Why no full-text search

  The corpus is a crawled neighbourhood, not a directory. Fuzzy matching over a
  partial corpus produces confident wrong answers ("that actor doesn't exist"
  when it simply was not crawled). Exact and prefix matching are honest about
  what is actually indexed.
  """

  import Ecto.Query

  alias AmicStore.{Actor, Repo}

  @default_limit 10

  @doc """
  Search for actors.

  Returns `[%{id, username, host, label}]` ordered by relevance.
  """
  @spec actors(String.t(), keyword()) :: [map()]
  def actors(query, opts \\ [])

  def actors(query, opts) when is_binary(query) do
    limit = Keyword.get(opts, :limit, @default_limit)
    term = query |> String.trim() |> strip_handle()

    if term == "" do
      []
    else
      search(term, limit)
    end
  end

  def actors(_query, _opts), do: []

  # `@alice@mastodon.example` and `alice@mastodon.example` both mean the same
  # thing; the leading `@` is decoration.
  defp strip_handle("@" <> rest), do: strip_handle(rest)
  defp strip_handle(term), do: term

  defp search(term, limit) do
    pattern = "%" <> escape_like(String.downcase(term)) <> "%"

    Repo.all(
      from(a in Actor,
        where:
          fragment("lower(?)", a.ap_id) == ^String.downcase(term) or
            ilike(a.preferred_username, ^pattern) or
            ilike(a.host, ^pattern),
        order_by: [
          # An exact id first, then username matches, then host matches.
          desc: fragment("lower(?) = ?", a.ap_id, ^String.downcase(term)),
          desc: fragment("? ilike ?", a.preferred_username, ^pattern),
          asc: a.preferred_username,
          asc: a.ap_id
        ],
        limit: ^limit,
        select: %{ap_id: a.ap_id, username: a.preferred_username, host: a.host}
      )
    )
    |> Enum.map(fn row ->
      %{
        "id" => row.ap_id,
        "username" => row.username,
        "host" => row.host,
        "label" => label(row)
      }
    end)
  end

  defp label(%{username: nil, ap_id: ap_id}), do: ap_id
  defp label(%{username: username, host: nil}), do: username
  defp label(%{username: username, host: host}), do: "@#{username}@#{host}"

  # `%` and `_` are LIKE wildcards; a user typing them should not widen the
  # search.
  defp escape_like(term) do
    term
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
