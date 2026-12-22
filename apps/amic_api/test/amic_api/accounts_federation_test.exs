defmodule AmicApi.AccountsFederationTest do
  use AmicStore.DataCase, async: false

  import Plug.Test
  import Plug.Conn

  alias AmicActivitypub.{Client, Signature}
  alias AmicApi.{GraphCache, HourlyLimit, KeyCache, Router}
  alias AmicStore.{Accounts, Actor, Crypto, Repo}

  @opts Router.init([])

  setup_all do
    {remote_priv, remote_pub} = Signature.generate_keypair()
    %{keypair: Crypto.generate_rsa_keypair(), remote_priv: remote_priv, remote_pub: remote_pub}
  end

  setup %{remote_pub: remote_pub} do
    KeyCache.clear()
    GraphCache.clear()
    HourlyLimit.clear()

    Application.put_env(:amic_api, :verify_opts,
      key_fetcher: fn _ -> {:ok, remote_pub} end,
      cache_keys: false
    )

    Application.put_env(:amic_api, :user_inbox_opts, deliver: :skip)

    on_exit(fn ->
      Application.delete_env(:amic_api, :verify_opts)
      Application.delete_env(:amic_api, :user_inbox_opts)
    end)

    :ok
  end

  defp json_req(method, path, body, opts \\ []) do
    cookie = Keyword.get(opts, :cookie)
    csrf = Keyword.get(opts, :csrf)

    c =
      conn(method, path, if(body, do: Jason.encode!(body), else: ""))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json")

    c = if cookie, do: put_req_header(c, "cookie", "amic_session=#{cookie}"), else: c
    c = if csrf, do: put_req_header(c, "x-csrf-token", csrf), else: c
    Router.call(c, @opts)
  end

  defp extract_cookie(conn) do
    case conn.resp_cookies["amic_session"] do
      %{value: val} -> val
      _ -> nil
    end
  end

  test "registration without invite -> admin approval on /v1/admin -> login & history", %{
    keypair: kp
  } do
    {:ok, _admin} = Accounts.create_admin("operator", "adminpassword123", keypair: kp)

    # 1. Alice registers without an invite code -> 202 pending.
    reg =
      json_req("POST", "/v1/auth/register", %{
        "username" => "alice",
        "password" => "alicepassword123",
        "note" => "Please approve me"
      })

    assert reg.status == 202
    reg_body = Jason.decode!(reg.resp_body)
    assert reg_body["status"] == "pending"
    alice_id = reg_body["user"]["id"]

    # Pending user is not exposed via WebFinger or /users/alice yet.
    assert Router.call(
             conn("GET", "/.well-known/webfinger?resource=acct:alice@amic.example"),
             @opts
           ).status ==
             404

    assert Router.call(conn("GET", "/users/alice"), @opts).status == 404

    # Pending user cannot log in yet.
    login_pending =
      json_req("POST", "/v1/auth/login", %{
        "username" => "alice",
        "password" => "alicepassword123"
      })

    assert login_pending.status == 403
    assert Jason.decode!(login_pending.resp_body)["error"] == "pending_approval"

    # 2. Admin signs in and approves Alice.
    admin_login =
      json_req("POST", "/v1/auth/login", %{
        "username" => "operator",
        "password" => "adminpassword123"
      })

    assert admin_login.status == 200
    admin_cookie = extract_cookie(admin_login)
    admin_csrf = Jason.decode!(admin_login.resp_body)["csrf_token"]

    overview = json_req("GET", "/v1/admin/overview", nil, cookie: admin_cookie)
    assert overview.status == 200
    assert Enum.any?(Jason.decode!(overview.resp_body)["pending_users"], &(&1["id"] == alice_id))

    # Missing CSRF is rejected.
    no_csrf = json_req("POST", "/v1/admin/users/#{alice_id}/approve", %{}, cookie: admin_cookie)
    assert no_csrf.status == 403

    approve =
      json_req("POST", "/v1/admin/users/#{alice_id}/approve", %{},
        cookie: admin_cookie,
        csrf: admin_csrf
      )

    assert approve.status == 200
    assert Jason.decode!(approve.resp_body)["user"]["status"] == "active"

    # 3. Alice can now sign in, is NOT an admin, and her graph queries are recorded in history.
    alice_login =
      json_req("POST", "/v1/auth/login", %{
        "username" => "alice",
        "password" => "alicepassword123"
      })

    assert alice_login.status == 200
    alice_cookie = extract_cookie(alice_login)
    alice_csrf = Jason.decode!(alice_login.resp_body)["csrf_token"]

    # Non-admin cannot access admin overview.
    assert json_req("GET", "/v1/admin/overview", nil, cookie: alice_cookie).status == 403

    # Seed a discoverable actor and request its graph as Alice.
    {:ok, _} =
      Repo.insert(
        Actor.changeset(%Actor{}, %{
          ap_id: "https://mastodon.social/users/mudasobwa",
          host: "mastodon.social",
          preferred_username: "mudasobwa",
          discoverable: true
        })
      )

    graph_conn =
      conn("GET", "/v1/graph/" <> URI.encode_www_form("https://mastodon.social/@mudasobwa"))
      |> put_req_header("cookie", "amic_session=#{alice_cookie}")
      |> Router.call(@opts)

    assert graph_conn.status == 200

    hist = json_req("GET", "/v1/me/history", nil, cookie: alice_cookie)
    assert hist.status == 200
    items = Jason.decode!(hist.resp_body)["items"]

    assert Enum.any?(
             items,
             &(&1["kind"] == "graph" and &1["query"] == "https://mastodon.social/users/mudasobwa")
           )

    # Alice can bookmark and publish a note.
    bm =
      json_req("POST", "/v1/me/bookmarks", %{"query" => "https://fosstodon.org/users/kev"},
        cookie: alice_cookie,
        csrf: alice_csrf
      )

    assert bm.status == 201

    # Recording duplicate handle forms returns unique handles when unique=true is passed.
    _dup1 =
      json_req("POST", "/v1/me/history", %{"kind" => "graph", "query" => "@kev@fosstodon.org"},
        cookie: alice_cookie,
        csrf: alice_csrf
      )

    _dup2 =
      json_req(
        "POST",
        "/v1/me/history",
        %{"kind" => "graph", "query" => "https://fosstodon.org/users/kev"},
        cookie: alice_cookie,
        csrf: alice_csrf
      )

    unique_hist = json_req("GET", "/v1/me/history?limit=8&unique=true", nil, cookie: alice_cookie)
    assert unique_hist.status == 200

    unique_labels =
      unique_hist.resp_body |> Jason.decode!() |> Map.fetch!("items") |> Enum.map(& &1["label"])

    assert unique_labels == Enum.uniq_by(unique_labels, &String.downcase/1)
    assert Enum.count(unique_labels, &(&1 == "@kev@fosstodon.org")) == 1

    note_res =
      json_req("POST", "/v1/me/notes", %{"content" => "Hello Fediverse from Amic!"},
        cookie: alice_cookie,
        csrf: alice_csrf
      )

    assert note_res.status == 201
    note_ap_id = Jason.decode!(note_res.resp_body)["note"]["ap_id"]

    # Outbox and individual note endpoint serve it.
    outbox = Router.call(conn("GET", "/users/alice/outbox"), @opts)
    assert outbox.status == 200
    assert Jason.decode!(outbox.resp_body)["totalItems"] == 1

    note_path = URI.parse(note_ap_id).path
    note_get = Router.call(conn("GET", note_path), @opts)
    assert note_get.status == 200
    assert Jason.decode!(note_get.resp_body)["type"] == "Note"
  end

  test "invite code enables instant registration and ActivityPub node endpoints", %{
    keypair: kp,
    remote_priv: remote_priv
  } do
    {:ok, admin} = Accounts.create_admin("operator", "adminpassword123", keypair: kp)
    {:ok, invite} = Accounts.create_invite(admin, %{max_uses: 1})

    reg =
      json_req("POST", "/v1/auth/register", %{
        "username" => "bob",
        "password" => "bobpassword123",
        "invite_code" => invite.code
      })

    assert reg.status == 201
    assert extract_cookie(reg) != nil

    # WebFinger resolves @bob@amic.example.
    wf = Router.call(conn("GET", "/.well-known/webfinger?resource=acct:bob@amic.example"), @opts)
    assert wf.status == 200
    wf_body = Jason.decode!(wf.resp_body)
    assert wf_body["subject"] == "acct:bob@amic.example"

    # Actor JSON served at /users/bob and /@bob.
    for path <- ["/users/bob", "/@bob"] do
      ap =
        conn("GET", path)
        |> put_req_header("accept", "application/activity+json")
        |> Router.call(@opts)

      assert ap.status == 200
      doc = Jason.decode!(ap.resp_body)
      assert doc["type"] == "Person"
      assert doc["id"] == "https://amic.example/users/bob"
      assert doc["publicKey"]["id"] == "https://amic.example/users/bob#main-key"
    end

    # Browser HTML profile served at /@bob.
    html =
      conn("GET", "/@bob")
      |> put_req_header("accept", "text/html")
      |> Router.call(@opts)

    assert html.status == 200
    assert html.resp_body =~ "@bob@amic.example"

    # Signed Follow to /users/bob/inbox adds remote follower.
    follow_body =
      Jason.encode!(%{
        "@context" => "https://www.w3.org/ns/activitystreams",
        "id" => "https://remote.example/activities/1",
        "type" => "Follow",
        "actor" => "https://remote.example/users/carol",
        "object" => "https://amic.example/users/bob"
      })

    date = Client.http_date()
    digest = Signature.digest(follow_body)

    {:ok, sig} =
      Signature.sign(
        "POST",
        "/users/bob/inbox",
        %{"host" => "amic.example", "date" => date, "digest" => digest},
        key_id: "https://remote.example/users/carol#main-key",
        private_key: remote_priv
      )

    inbox_res =
      conn("POST", "/users/bob/inbox", follow_body)
      |> Map.put(:host, "amic.example")
      |> put_req_header("content-type", "application/activity+json")
      |> put_req_header("date", date)
      |> put_req_header("digest", digest)
      |> put_req_header("signature", sig)
      |> Router.call(@opts)

    assert inbox_res.status == 202

    followers = Router.call(conn("GET", "/users/bob/followers"), @opts)
    assert followers.status == 200

    assert Jason.decode!(followers.resp_body)["orderedItems"] == [
             "https://remote.example/users/carol"
           ]
  end

  test "web UI pages render cleanly" do
    for path <- ["/login", "/register", "/account", "/admin"] do
      res = Router.call(conn("GET", path), @opts)
      assert res.status == 200
      assert res.resp_body =~ "<!DOCTYPE html>"
    end
  end

  test "approved suggestions: add, list, remove, and export as a portable document", %{
    keypair: kp
  } do
    {:ok, admin} = Accounts.create_admin("operator", "adminpassword123", keypair: kp)
    {:ok, invite} = Accounts.create_invite(admin, %{max_uses: 1})

    reg =
      json_req("POST", "/v1/auth/register", %{
        "username" => "carol",
        "password" => "carolpassword123",
        "invite_code" => invite.code
      })

    assert reg.status == 201
    cookie = extract_cookie(reg)
    csrf = Jason.decode!(reg.resp_body)["csrf_token"]

    target = "https://mastodon.social/users/alice"

    # Nothing approved yet.
    empty = json_req("GET", "/v1/me/approved", nil, cookie: cookie)
    assert empty.status == 200
    assert Jason.decode!(empty.resp_body)["items"] == []

    # Approving without a CSRF token is refused.
    no_csrf =
      json_req("POST", "/v1/me/approved", %{"actor" => target}, cookie: cookie)

    assert no_csrf.status == 403

    # Approve it.
    approved =
      json_req("POST", "/v1/me/approved", %{"actor" => target},
        cookie: cookie,
        csrf: csrf
      )

    assert approved.status == 201

    # Approving twice is a no-op, not a duplicate row.
    again =
      json_req("POST", "/v1/me/approved", %{"actor" => target},
        cookie: cookie,
        csrf: csrf
      )

    assert again.status == 201

    listed = json_req("GET", "/v1/me/approved", nil, cookie: cookie)
    doc = Jason.decode!(listed.resp_body)

    assert doc["format"] == "amic-approved-suggestions/1"
    assert is_binary(doc["exportedAt"])
    assert doc["handle"] == "@carol@amic.example"
    assert Enum.map(doc["items"], & &1["actor"]) == [target]
    assert is_binary(hd(doc["items"])["handle"])

    # Removing takes it off the list again.
    removed =
      json_req("DELETE", "/v1/me/approved", %{"actor" => target},
        cookie: cookie,
        csrf: csrf
      )

    assert removed.status == 200

    after_removal = json_req("GET", "/v1/me/approved", nil, cookie: cookie)
    assert Jason.decode!(after_removal.resp_body)["items"] == []

    # Signed-out callers get 401, not an empty list.
    assert json_req("GET", "/v1/me/approved", nil).status == 401
  end

  test "approved suggestions carry notes, and a document can be imported", %{keypair: kp} do
    {:ok, admin} = Accounts.create_admin("operator", "adminpassword123", keypair: kp)
    {:ok, invite} = Accounts.create_invite(admin, %{max_uses: 1})

    reg =
      json_req("POST", "/v1/auth/register", %{
        "username" => "dave",
        "password" => "davepassword123",
        "invite_code" => invite.code
      })

    cookie = extract_cookie(reg)
    csrf = Jason.decode!(reg.resp_body)["csrf_token"]

    target = "https://mastodon.social/users/alice"

    _ =
      json_req("POST", "/v1/me/approved", %{"actor" => target},
        cookie: cookie,
        csrf: csrf
      )

    # A note can be attached to an approval.
    noted =
      json_req(
        "PATCH",
        "/v1/me/approved/note",
        %{"actor" => target, "note" => "writes about compilers"},
        cookie: cookie,
        csrf: csrf
      )

    assert noted.status == 200

    doc = json_req("GET", "/v1/me/approved", nil, cookie: cookie).resp_body |> Jason.decode!()
    assert hd(doc["items"])["note"] == "writes about compilers"

    # A note on an actor that is not on the list is a 404, not a silent create.
    stray =
      json_req(
        "PATCH",
        "/v1/me/approved/note",
        %{"actor" => "https://x.example/nobody", "note" => "hi"},
        cookie: cookie,
        csrf: csrf
      )

    assert stray.status == 404

    # A blank note clears it rather than storing an empty string.
    cleared =
      json_req("PATCH", "/v1/me/approved/note", %{"actor" => target, "note" => "   "},
        cookie: cookie,
        csrf: csrf
      )

    assert cleared.status == 200

    doc2 = json_req("GET", "/v1/me/approved", nil, cookie: cookie).resp_body |> Jason.decode!()
    assert hd(doc2["items"])["note"] == nil

    # Importing merges: the existing approval survives, a new one is added, and
    # the note from the document is applied.
    import_body = %{
      "format" => "amic-approved-suggestions/1",
      "items" => [
        %{"actor" => target, "note" => "from the export"},
        %{"actor" => "https://mastodon.social/users/bob", "note" => "also from the export"},
        %{"actor" => ""}
      ]
    }

    imported =
      json_req("POST", "/v1/me/approved/import", import_body, cookie: cookie, csrf: csrf)

    assert imported.status == 200
    result = Jason.decode!(imported.resp_body)
    assert result["added"] == 1
    assert result["updated"] == 1
    assert result["skipped"] == 1

    doc3 = json_req("GET", "/v1/me/approved", nil, cookie: cookie).resp_body |> Jason.decode!()
    by_actor = Map.new(doc3["items"], &{&1["actor"], &1})
    assert by_actor[target]["note"] == "from the export"
    assert by_actor["https://mastodon.social/users/bob"]["note"] == "also from the export"

    # A document without an items list is rejected.
    bad = json_req("POST", "/v1/me/approved/import", %{"nope" => []}, cookie: cookie, csrf: csrf)
    assert bad.status == 400
  end
end
