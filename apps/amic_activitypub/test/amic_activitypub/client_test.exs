defmodule AmicActivitypub.ClientTest do
  use ExUnit.Case, async: true

  alias AmicActivitypub.Client

  describe "normalise_actor/1" do
    test "extracts the common fields" do
      doc = %{
        "id" => "https://a.example/users/alice",
        "preferredUsername" => "alice",
        "name" => "Alice",
        "inbox" => "https://a.example/users/alice/inbox",
        "following" => "https://a.example/users/alice/following",
        "followers" => "https://a.example/users/alice/followers"
      }

      actor = Client.normalise_actor(doc)
      assert actor.id == "https://a.example/users/alice"
      assert actor.preferred_username == "alice"
      assert actor.name == "Alice"
      assert actor.following == "https://a.example/users/alice/following"
    end

    test "handles collection objects rather than bare URLs" do
      doc = %{
        "id" => "https://a.example/users/alice",
        "following" => %{"id" => "https://a.example/users/alice/following"}
      }

      assert Client.normalise_actor(doc).following == "https://a.example/users/alice/following"
    end

    test "extracts the public key PEM" do
      doc = %{
        "id" => "https://a.example/alice",
        "publicKey" => %{"id" => "https://a.example/alice#main-key", "publicKeyPem" => "PEM"}
      }

      assert Client.normalise_actor(doc).public_key_pem == "PEM"
    end

    test "extracts languages from attachments" do
      doc = %{
        "id" => "https://a.example/alice",
        "attachment" => [%{"name" => "Languages", "value" => "ca, en"}]
      }

      assert Client.normalise_actor(doc).langs == ["ca", "en"]
    end

    test "defaults discoverable to true" do
      assert Client.normalise_actor(%{"id" => "x"}).discoverable == true
    end

    test "degrades gracefully on a minimal document" do
      actor = Client.normalise_actor(%{"id" => "https://a.example/alice"})
      assert actor.preferred_username == nil
      assert actor.following == nil
      assert actor.langs == []
    end
  end

  describe "fetch_actor/2 with an injected http client" do
    test "returns a normalised actor" do
      fake = fn _url, _headers, _opts ->
        {:ok, %{"id" => "https://a.example/alice", "preferredUsername" => "alice"}}
      end

      assert {:ok, actor} = Client.fetch_actor("https://a.example/alice", http_client: fake)
      assert actor.preferred_username == "alice"
    end

    test "propagates http errors" do
      fake = fn _url, _headers, _opts -> {:error, {:http_status, 403}} end

      assert {:error, {:http_status, 403}} =
               Client.fetch_actor("https://a.example/alice", http_client: fake)
    end

    test "rejects invalid json" do
      fake = fn _url, _headers, _opts -> {:ok, "not json"} end

      assert {:error, {:invalid_json, _}} =
               Client.fetch_actor("https://a.example/alice", http_client: fake)
    end
  end

  describe "fetch_collection/2" do
    test "reads inline orderedItems" do
      fake = fn _url, _headers, _opts ->
        {:ok, %{"orderedItems" => ["https://a.example/bob", "https://a.example/carol"]}}
      end

      assert {:ok, items} =
               Client.fetch_collection("https://a.example/alice/following", http_client: fake)

      assert items == ["https://a.example/bob", "https://a.example/carol"]
    end

    test "reads object items" do
      fake = fn _url, _headers, _opts ->
        {:ok, %{"orderedItems" => [%{"id" => "https://a.example/bob"}]}}
      end

      assert {:ok, ["https://a.example/bob"]} =
               Client.fetch_collection("https://a.example/x", http_client: fake)
    end

    test "follows the first page when items are not inline" do
      fake = fn
        "https://a.example/alice/following", _h, _o ->
          {:ok, %{"first" => "https://a.example/alice/following?page=1"}}

        "https://a.example/alice/following?page=1", _h, _o ->
          {:ok, %{"orderedItems" => ["https://a.example/bob"]}}
      end

      assert {:ok, ["https://a.example/bob"]} =
               Client.fetch_collection("https://a.example/alice/following", http_client: fake)
    end

    test "follows next links across multiple pages up to max_pages" do
      fake = fn
        "https://a.example/alice/following", _h, _o ->
          {:ok, %{"first" => "https://a.example/alice/following?page=1"}}

        "https://a.example/alice/following?page=1", _h, _o ->
          {:ok,
           %{
             "orderedItems" => ["https://a.example/bob"],
             "next" => "https://a.example/alice/following?page=2"
           }}

        "https://a.example/alice/following?page=2", _h, _o ->
          {:ok,
           %{
             "orderedItems" => ["https://a.example/carol"],
             "next" => "https://a.example/alice/following?page=3"
           }}

        "https://a.example/alice/following?page=3", _h, _o ->
          {:ok, %{"orderedItems" => ["https://a.example/dave"]}}
      end

      assert {:ok, ["https://a.example/bob", "https://a.example/carol"]} =
               Client.fetch_collection("https://a.example/alice/following",
                 http_client: fake,
                 max_pages: 3
               )
    end

    test "fetch_outbox/2 returns only publicly addressable posts" do
      fake = fn _url, _h, _o ->
        {:ok,
         %{
           "orderedItems" => [
             %{
               "type" => "Create",
               "to" => ["https://www.w3.org/ns/activitystreams#Public"],
               "object" => %{
                 "id" => "https://a.example/posts/1",
                 "type" => "Note",
                 "content" => "<p>Hello Rust!</p>"
               }
             },
             %{
               "type" => "Create",
               "to" => ["https://a.example/alice/followers"],
               "object" => %{
                 "id" => "https://a.example/posts/2",
                 "type" => "Note",
                 "content" => "<p>Followers only</p>"
               }
             }
           ]
         }}
      end

      assert {:ok,
              [%{ap_id: "https://a.example/posts/1", text: "<p>Hello Rust!</p>", hashtags: []}]} =
               Client.fetch_outbox("https://a.example/alice/outbox", http_client: fake)
    end

    test "fetch_outbox/2 extracts ActivityPub Hashtag tags preserving casing" do
      fake = fn _url, _h, _o ->
        {:ok,
         %{
           "orderedItems" => [
             %{
               "type" => "Create",
               "to" => ["https://www.w3.org/ns/activitystreams#Public"],
               "object" => %{
                 "id" => "https://a.example/posts/1",
                 "type" => "Note",
                 "content" => "<p>Hello #Elixir!</p>",
                 "tag" => [
                   %{"type" => "Hashtag", "name" => "#Elixir"},
                   %{"type" => "Hashtag", "name" => "Fediverse"},
                   %{"type" => "Hashtag", "name" => "#elixir"},
                   %{"type" => "Hashtag", "name" => "#2026"},
                   %{"type" => "Mention", "name" => "@bob"},
                   %{"type" => "Emoji", "name" => ":blobcat:"}
                 ]
               }
             }
           ]
         }}
      end

      assert {:ok, [%{hashtags: ["#Elixir", "#Fediverse"]}]} =
               Client.fetch_outbox("https://a.example/alice/outbox", http_client: fake)
    end

    test "returns an empty list for an unrecognised shape" do
      fake = fn _url, _headers, _opts -> {:ok, %{"type" => "Collection"}} end

      assert {:ok, []} = Client.fetch_collection("https://a.example/x", http_client: fake)
    end

    test "propagates errors" do
      fake = fn _url, _headers, _opts -> {:error, {:http_status, 500}} end

      assert {:error, {:http_status, 500}} =
               Client.fetch_collection("https://a.example/x", http_client: fake)
    end
  end

  describe "resolve_webfinger/3" do
    test "extracts the rel=self ActivityPub link" do
      fake = fn url, _headers, _opts ->
        assert url ==
                 "https://lemmy.world/.well-known/webfinger?resource=acct%3Aalice%40lemmy.world"

        {:ok,
         %{
           "subject" => "acct:alice@lemmy.world",
           "links" => [
             %{
               "rel" => "http://webfinger.net/rel/profile-page",
               "href" => "https://lemmy.world/u/alice"
             },
             %{
               "rel" => "self",
               "type" => "application/activity+json",
               "href" => "https://lemmy.world/u/alice"
             }
           ]
         }}
      end

      assert {:ok, "https://lemmy.world/u/alice"} =
               Client.resolve_webfinger("lemmy.world", "alice", http_client: fake)
    end

    test "rejects unsafe target URLs returned by WebFinger" do
      fake = fn _url, _headers, _opts ->
        {:ok,
         %{
           "links" => [
             %{
               "rel" => "self",
               "type" => "application/activity+json",
               "href" => "http://127.0.0.1/users/evil"
             }
           ]
         }}
      end

      assert {:error, :unsafe_url} =
               Client.resolve_webfinger("evil.example", "evil", http_client: fake)
    end
  end

  describe "http_date/1" do
    test "formats as RFC 1123" do
      dt = ~U[2026-12-12 06:58:00Z]
      assert Client.http_date(dt) == "Sat, 12 Dec 2026 06:58:00 GMT"
    end
  end

  describe "default_user_agent/0" do
    test "identifies Amic and offers an opt-out path" do
      ua = Client.default_user_agent()
      assert ua =~ "Amic"
      assert ua =~ "opt-out"
    end
  end
end
