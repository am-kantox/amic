defmodule AmicApi.UserFederation do
  @moduledoc """
  Per-user ActivityPub identity and federation for locally registered users.

  Each active `AmicStore.LocalUser` is a full ActivityPub `Person` actor at
  `https://<host>/users/<username>`, with its own RSA-2048 signing key,
  WebFinger record (`acct:<username>@<host>`), inbox, outbox, followers, and
  following collections.
  """

  alias AmicActivitypub.Client
  alias AmicApi.{Delivery, Discovery}
  alias AmicStore.{Accounts, LocalUser, LocalUserNote}

  @as_public "https://www.w3.org/ns/activitystreams#Public"

  @doc "Public origin (scheme + host + optional port) of this Amic node."
  @spec base_url() :: String.t()
  def base_url do
    uri =
      URI.parse(Application.get_env(:amic_api, :aggregator_id, "https://amic.example/actor"))

    port_suffix =
      if uri.port && uri.port not in [80, 443] do
        ":#{uri.port}"
      else
        ""
      end

    "#{uri.scheme || "https"}://#{uri.host || "amic.example"}#{port_suffix}"
  end

  @doc "Hostname of this Amic node."
  @spec host() :: String.t()
  def host do
    Application.get_env(:amic_api, :aggregator_id, "https://amic.example/actor")
    |> URI.parse()
    |> Map.get(:host) || "amic.example"
  end

  @spec actor_id(LocalUser.t()) :: String.t()
  def actor_id(%LocalUser{username: username}), do: "#{base_url()}/users/#{username}"

  @spec profile_url(LocalUser.t()) :: String.t()
  def profile_url(%LocalUser{username: username}), do: "#{base_url()}/@#{username}"

  @spec key_id(LocalUser.t()) :: String.t()
  def key_id(%LocalUser{} = user), do: "#{actor_id(user)}#main-key"

  @spec handle(LocalUser.t()) :: String.t()
  def handle(%LocalUser{username: username}), do: "@#{username}@#{host()}"

  @doc """
  Build the ActivityPub `Person` document for a local user.

  Pass `include_fep_844e: true` to attach FEP-844e capability discovery
  (`@context` `implements` term and `generator.implements`). Defaults to
  `false` so capability metadata is only served to authenticated callers.
  """
  @spec actor_document(LocalUser.t(), keyword()) :: map()
  def actor_document(%LocalUser{} = user, opts \\ []) do
    id = actor_id(user)
    include_fep_844e? = Keyword.get(opts, :include_fep_844e, false)

    context =
      if include_fep_844e? do
        [
          "https://www.w3.org/ns/activitystreams",
          "https://w3id.org/security/v1",
          Discovery.fep_844e_context()
        ]
      else
        [
          "https://www.w3.org/ns/activitystreams",
          "https://w3id.org/security/v1"
        ]
      end

    doc = %{
      "@context" => context,
      "id" => id,
      "type" => "Person",
      "preferredUsername" => user.username,
      "name" => user.display_name || user.username,
      "summary" => format_summary(user.bio),
      "url" => profile_url(user),
      "inbox" => "#{id}/inbox",
      "outbox" => "#{id}/outbox",
      "followers" => "#{id}/followers",
      "following" => "#{id}/following",
      "endpoints" => %{
        "sharedInbox" => "#{base_url()}/inbox"
      },
      "discoverable" => user.discoverable != false,
      "manuallyApprovesFollowers" => false,
      "publicKey" => %{
        "id" => key_id(user),
        "owner" => id,
        "publicKeyPem" => user.public_key_pem
      }
    }

    if include_fep_844e?, do: Map.put(doc, "generator", Discovery.fep_844e_generator()), else: doc
  end

  @doc "Build the WebFinger JRD payload for a local user."
  @spec webfinger_document(LocalUser.t()) :: map()
  def webfinger_document(%LocalUser{} = user) do
    %{
      "subject" => "acct:#{user.username}@#{host()}",
      "aliases" => [profile_url(user), actor_id(user)],
      "links" => [
        %{
          "rel" => "http://webfinger.net/rel/profile-page",
          "type" => "text/html",
          "href" => profile_url(user)
        },
        %{
          "rel" => "self",
          "type" => "application/activity+json",
          "href" => actor_id(user)
        }
      ]
    }
  end

  @doc "Build the user's `OrderedCollection` outbox."
  @spec outbox_collection(LocalUser.t()) :: map()
  def outbox_collection(%LocalUser{} = user) do
    notes = Accounts.list_notes(user, limit: 40)
    id = "#{actor_id(user)}/outbox"

    %{
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => id,
      "type" => "OrderedCollection",
      "totalItems" => length(notes),
      "orderedItems" => Enum.map(notes, &wrap_create_note(user, &1))
    }
  end

  @doc "Build the user's `OrderedCollection` of accepted followers."
  @spec followers_collection(LocalUser.t()) :: map()
  def followers_collection(%LocalUser{} = user) do
    items =
      user
      |> Accounts.list_follows("follower", state: "accepted")
      |> Enum.map(& &1.remote_ap_id)

    %{
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => "#{actor_id(user)}/followers",
      "type" => "OrderedCollection",
      "totalItems" => length(items),
      "orderedItems" => items
    }
  end

  @doc "Build the user's `OrderedCollection` of accepted following."
  @spec following_collection(LocalUser.t()) :: map()
  def following_collection(%LocalUser{} = user) do
    items =
      user
      |> Accounts.list_follows("following", state: "accepted")
      |> Enum.map(& &1.remote_ap_id)

    %{
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => "#{actor_id(user)}/following",
      "type" => "OrderedCollection",
      "totalItems" => length(items),
      "orderedItems" => items
    }
  end

  @doc "Render a `LocalUserNote` as an ActivityPub `Note` object."
  @spec note_object(LocalUser.t(), LocalUserNote.t()) :: map()
  def note_object(%LocalUser{} = user, %LocalUserNote{} = note) do
    base = %{
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => note.ap_id,
      "type" => "Note",
      "attributedTo" => actor_id(user),
      "published" => DateTime.to_iso8601(note.published_at),
      "to" => [@as_public],
      "cc" => ["#{actor_id(user)}/followers"],
      "content" => format_note_html(note.content)
    }

    if note.in_reply_to, do: Map.put(base, "inReplyTo", note.in_reply_to), else: base
  end

  @doc """
  Handle an inbound ActivityPub activity delivered to `user`'s inbox.
  `signer` must already be verified via HTTP Signatures.
  """
  @spec handle_inbox(LocalUser.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def handle_inbox(%LocalUser{} = user, signer, activity, opts \\ []) when is_binary(signer) do
    case activity do
      %{"type" => "Follow"} = follow ->
        {:ok, _} =
          Accounts.upsert_follow(user, "follower", signer,
            state: "accepted",
            activity_id: follow["id"]
          )

        accept = %{
          "@context" => "https://www.w3.org/ns/activitystreams",
          "id" => "#{actor_id(user)}/activities/#{unique_id()}",
          "type" => "Accept",
          "actor" => actor_id(user),
          "to" => [signer],
          "object" => follow
        }

        deliver_as_user(user, signer, accept, opts)
        {:ok, %{"status" => "accepted", "activity" => "Follow"}}

      %{"type" => "Undo", "object" => %{"type" => "Follow"}} ->
        :ok = Accounts.remove_follow(user, "follower", signer)
        {:ok, %{"status" => "accepted", "activity" => "Undo"}}

      %{"type" => "Accept", "object" => %{"type" => "Follow"}} ->
        :ok = Accounts.accept_follow(user, "following", signer)
        {:ok, %{"status" => "accepted", "activity" => "Accept"}}

      %{"type" => "Reject", "object" => %{"type" => "Follow"}} ->
        :ok = Accounts.remove_follow(user, "following", signer)
        {:ok, %{"status" => "accepted", "activity" => "Reject"}}

      %{"type" => type} when type in ["Create", "Delete", "Update", "Like", "Announce"] ->
        {:ok, %{"status" => "accepted", "activity" => type}}

      %{"type" => other} ->
        {:error, {:unsupported_activity, other}}

      _ ->
        {:error, :malformed_activity}
    end
  end

  @doc """
  Send a signed ActivityPub `Follow` from `user` to `remote_ap_id`.
  """
  @spec follow_remote(LocalUser.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def follow_remote(%LocalUser{} = user, remote_ap_id, opts \\ []) do
    if Client.safe_url?(remote_ap_id) do
      activity_id = "#{actor_id(user)}/activities/#{unique_id()}"

      follow = %{
        "@context" => "https://www.w3.org/ns/activitystreams",
        "id" => activity_id,
        "type" => "Follow",
        "actor" => actor_id(user),
        "object" => remote_ap_id
      }

      with {:ok, _} <-
             Accounts.upsert_follow(user, "following", remote_ap_id,
               state: "pending",
               activity_id: activity_id
             ) do
        deliver_as_user(user, remote_ap_id, follow, opts)
        {:ok, follow}
      end
    else
      {:error, :unsafe_url}
    end
  end

  @doc """
  Send a signed ActivityPub `Undo(Follow)` from `user` to `remote_ap_id`.
  """
  @spec unfollow_remote(LocalUser.t(), String.t(), keyword()) :: :ok | {:error, term()}
  def unfollow_remote(%LocalUser{} = user, remote_ap_id, opts \\ []) do
    if Client.safe_url?(remote_ap_id) do
      undo = %{
        "@context" => "https://www.w3.org/ns/activitystreams",
        "id" => "#{actor_id(user)}/activities/#{unique_id()}",
        "type" => "Undo",
        "actor" => actor_id(user),
        "object" => %{
          "type" => "Follow",
          "actor" => actor_id(user),
          "object" => remote_ap_id
        }
      }

      :ok = Accounts.remove_follow(user, "following", remote_ap_id)
      deliver_as_user(user, remote_ap_id, undo, opts)
      :ok
    else
      {:error, :unsafe_url}
    end
  end

  @doc """
  Publish a public ActivityPub `Note` from `user` and deliver `Create(Note)`
  to all accepted followers.
  """
  @spec publish_note(LocalUser.t(), String.t(), keyword()) ::
          {:ok, LocalUserNote.t()} | {:error, term()}
  def publish_note(%LocalUser{} = user, content, opts \\ []) when is_binary(content) do
    ap_id = "#{actor_id(user)}/statuses/#{unique_id()}"

    with {:ok, note} <- Accounts.create_note(user, ap_id, content, opts) do
      create_activity = wrap_create_note(user, note)

      user
      |> Accounts.list_follows("follower", state: "accepted")
      |> Enum.each(fn follower ->
        deliver_as_user(user, follower.remote_ap_id, create_activity, opts)
      end)

      {:ok, note}
    end
  end

  defp wrap_create_note(user, note) do
    %{
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => "#{note.ap_id}/activity",
      "type" => "Create",
      "actor" => actor_id(user),
      "published" => DateTime.to_iso8601(note.published_at),
      "to" => [@as_public],
      "cc" => ["#{actor_id(user)}/followers"],
      "object" => Map.delete(note_object(user, note), "@context")
    }
  end

  defp deliver_as_user(_user, _target, _activity, deliver: :skip), do: :ok

  defp deliver_as_user(user, target, activity, opts) do
    case Keyword.get(opts, :deliver) do
      :skip ->
        :ok

      fun when is_function(fun, 3) ->
        fun.(user, target, activity)

      nil ->
        Delivery.enqueue_activity_as_user(user, target, activity, opts)
    end
  end

  defp format_summary(nil), do: "<p>Registered on Amic.</p>"
  defp format_summary(""), do: "<p>Registered on Amic.</p>"
  defp format_summary(bio), do: "<p>#{escape_html(bio)}</p>"

  defp format_note_html(text), do: "<p>#{escape_html(text)}</p>"

  defp escape_html(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  defp unique_id do
    Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
  end
end
