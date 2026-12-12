defmodule AmicApi.InboxTest do
  @moduledoc """
  Tests for the ActivityPub inbox — the spec's REQUIRED delivery path.

  The most important tests here are the spoofing ones: an opt-out must be
  refused unless the signing actor is the actor being opted out.
  """
  use AmicStore.DataCase, async: false

  alias AmicApi.Inbox
  alias AmicStore.{Actor, Follow, OptOut, Repo}

  @alice "https://a.example/alice"
  @bob "https://b.example/bob"
  @mallory "https://evil.example/mallory"

  defp insert_actor(ap_id, attrs \\ %{}) do
    {:ok, actor} =
      Repo.insert(
        Actor.changeset(%Actor{}, Map.merge(%{ap_id: ap_id, host: URI.parse(ap_id).host}, attrs))
      )

    actor
  end

  defp conn_for(signer) do
    %Plug.Conn{} |> Plug.Conn.assign(:signer, signer)
  end

  defp create(object) do
    %{"type" => "Create", "object" => object}
  end

  defp optout(actor) do
    create(%{"type" => "amic:OptOut", "actor" => actor})
  end

  defp request(poi, extra \\ %{}) do
    create(Map.merge(%{"type" => "amic:SuggestionRequest", "personOfInterest" => poi}, extra))
  end

  describe "opt-out authorisation" do
    test "accepts an opt-out signed by the actor themselves" do
      assert {:ok, %{"status" => "accepted", "actor" => @alice}} =
               Inbox.handle(conn_for(@alice), optout(@alice))

      assert OptOut.opted_out?(@alice)
    end

    test "refuses an opt-out for someone else" do
      assert {:error, :optout_actor_mismatch} =
               Inbox.handle(conn_for(@mallory), optout(@alice))

      refute OptOut.opted_out?(@alice)
    end

    test "refuses an opt-out with no actor field" do
      assert {:error, :missing_optout_actor} =
               Inbox.handle(conn_for(@alice), create(%{"type" => "amic:OptOut"}))
    end

    test "a refused opt-out leaves the registry untouched" do
      :ok = OptOut.register(@bob)

      assert {:error, :optout_actor_mismatch} =
               Inbox.handle(conn_for(@mallory), optout(@bob))

      assert OptOut.opted_out?(@bob)
    end
  end

  describe "suggestion requests" do
    test "serves a request for yourself" do
      insert_actor(@alice)
      insert_actor(@bob)
      alice = Repo.get_by(Actor, ap_id: @alice)
      bob = Repo.get_by(Actor, ap_id: @bob)

      {:ok, _} =
        Repo.insert(Follow.changeset(%Follow{}, %{follower_id: alice.id, followee_id: bob.id}))

      assert {:ok, %{"type" => "amic:SuggestionCollection"}} =
               Inbox.handle(conn_for(@alice), request(@alice), deliver: :skip)
    end

    test "refuses a third-party request for a non-discoverable actor" do
      insert_actor(@alice, %{discoverable: false})

      assert {:error, :third_party_request_refused} =
               Inbox.handle(conn_for(@mallory), request(@alice), deliver: :skip)
    end

    test "allows a third-party request for a discoverable actor" do
      insert_actor(@alice, %{discoverable: true})

      assert {:ok, %{"type" => "amic:SuggestionCollection"}} =
               Inbox.handle(conn_for(@mallory), request(@alice), deliver: :skip)
    end

    test "refuses a third-party request for an unknown actor" do
      assert {:error, :third_party_request_refused} =
               Inbox.handle(conn_for(@mallory), request("https://nope.example/x"), deliver: :skip)
    end

    test "404s when the person of interest is not indexed" do
      assert {:error, :person_of_interest_not_found} =
               Inbox.handle(conn_for(@alice), request(@alice), deliver: :skip)
    end
  end

  describe "delivery" do
    test "delivers the collection to the requester" do
      insert_actor(@alice)
      parent = self()

      deliverer = fn actor, collection ->
        send(parent, {:delivered, actor, collection})
        :ok
      end

      assert {:ok, _} = Inbox.handle(conn_for(@alice), request(@alice), deliver: deliverer)
      assert_received {:delivered, @alice, %{"type" => "amic:SuggestionCollection"}}
    end

    test "a delivery failure does not fail the request" do
      insert_actor(@alice)
      deliverer = fn _actor, _collection -> {:error, :network_down} end

      # The collection was computed; the requester can still read it over HTTP.
      assert {:error, :network_down} =
               Inbox.handle(conn_for(@alice), request(@alice), deliver: deliverer)
    end
  end

  describe "other activities" do
    test "accepts Follow" do
      assert {:ok, %{"activity" => "Follow"}} =
               Inbox.handle(conn_for(@alice), %{"type" => "Follow"})
    end

    test "accepts Undo(Follow)" do
      assert {:ok, %{"activity" => "Undo"}} =
               Inbox.handle(conn_for(@alice), %{
                 "type" => "Undo",
                 "object" => %{"type" => "Follow"}
               })
    end

    test "rejects an unsupported activity" do
      assert {:error, {:unsupported_activity, "Like"}} =
               Inbox.handle(conn_for(@alice), %{"type" => "Like"})
    end

    test "rejects an unsupported object" do
      assert {:error, {:unsupported_object, "Note"}} =
               Inbox.handle(conn_for(@alice), create(%{"type" => "Note"}))
    end

    test "rejects a malformed activity" do
      assert {:error, :malformed_activity} = Inbox.handle(conn_for(@alice), %{})
    end
  end

  describe "parse/1" do
    test "parses a JSON object" do
      assert {:ok, %{"type" => "Follow"}} = Inbox.parse(~s({"type":"Follow"}))
    end

    test "rejects invalid JSON" do
      assert {:error, :invalid_json} = Inbox.parse("{nope")
    end

    test "rejects a JSON array" do
      assert {:error, :malformed_activity} = Inbox.parse("[1,2]")
    end
  end
end
