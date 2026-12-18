defmodule AmicStore.AccountsTest do
  use AmicStore.DataCase, async: false

  alias AmicStore.{Accounts, Crypto, InviteCode, LocalUser}

  setup_all do
    %{keypair: Crypto.generate_rsa_keypair()}
  end

  describe "registration with and without invite codes" do
    test "without invite code, user is pending until approved by admin", %{
      keypair: {expected_pem, _} = kp
    } do
      {:ok, admin} = Accounts.create_admin("operator", "supersecretpass1", keypair: kp)

      {:ok, %LocalUser{status: "pending"} = user} =
        Accounts.register(
          %{
            username: "Alice",
            password: "strongpassword123",
            note: "Hello from the Fediverse"
          },
          keypair: kp
        )

      assert user.username == "alice"
      assert user.registration_note == "Hello from the Fediverse"
      assert {:error, :pending_approval} = Accounts.authenticate("alice", "strongpassword123")
      assert nil == Accounts.get_active_by_username("alice")

      {:ok, approved} = Accounts.approve_user(user.id, admin)
      assert approved.status == "active"
      assert approved.approved_by_id == admin.id
      assert {:ok, authed} = Accounts.authenticate("alice", "strongpassword123")
      assert authed.id == user.id

      assert {:ok, pem} = Accounts.decrypt_private_key(approved)
      assert pem == expected_pem
    end

    test "with a valid invite code, user is activated immediately and invite count increments", %{
      keypair: kp
    } do
      {:ok, admin} = Accounts.create_admin("operator", "supersecretpass1", keypair: kp)
      {:ok, invite} = Accounts.create_invite(admin, %{max_uses: 1, note: "For Bob"})

      assert InviteCode.active?(invite)

      {:ok, %LocalUser{status: "active"} = bob} =
        Accounts.register(
          %{username: "bob", password: "bobpassword123", invite_code: invite.code},
          keypair: kp
        )

      assert bob.invite_code_id == invite.id
      assert {:ok, _} = Accounts.authenticate("bob", "bobpassword123")

      # Second use of single-use invite fails.
      assert {:error, :invalid_invite_code} =
               Accounts.register(
                 %{username: "carol", password: "carolpassword123", invite_code: invite.code},
                 keypair: kp
               )
    end

    test "revoked invite code cannot be used", %{keypair: kp} do
      {:ok, admin} = Accounts.create_admin("operator", "supersecretpass1", keypair: kp)
      {:ok, invite} = Accounts.create_invite(admin, %{max_uses: 5})
      {:ok, revoked} = Accounts.revoke_invite(invite.id)
      refute InviteCode.active?(revoked)

      assert {:error, :invalid_invite_code} =
               Accounts.register(
                 %{username: "dave", password: "davepassword123", invite_code: invite.code},
                 keypair: kp
               )
    end

    test "rejects short passwords and reserved or duplicate usernames", %{keypair: kp} do
      assert {:error, :invalid_password} =
               Accounts.register(%{username: "alice", password: "short"}, keypair: kp)

      assert {:error, changeset} =
               Accounts.register(%{username: "admin", password: "longenoughpass"}, keypair: kp)

      assert changeset.errors[:username] != nil

      {:ok, _} =
        Accounts.register(%{username: "eve", password: "longenoughpass"}, keypair: kp)

      assert {:error, dup} =
               Accounts.register(%{username: "EVE", password: "longenoughpass"}, keypair: kp)

      assert dup.errors[:username] != nil
    end
  end

  describe "sessions, history, follows, and notes" do
    test "creates, resolves, and revokes sessions; suspending revokes sessions", %{keypair: kp} do
      {:ok, admin} = Accounts.create_admin("operator", "supersecretpass1", keypair: kp)
      {:ok, invite} = Accounts.create_invite(admin, %{max_uses: 1})

      {:ok, user} =
        Accounts.register(
          %{username: "alice", password: "strongpassword123", invite_code: invite.code},
          keypair: kp
        )

      {:ok, token, session} = Accounts.create_session(user)
      assert {:ok, found_session, found_user} = Accounts.get_session(token)
      assert found_session.id == session.id
      assert found_user.id == user.id

      {:ok, _} = Accounts.suspend_user(user.id, admin)
      assert :error = Accounts.get_session(token)
      assert {:error, :account_suspended} = Accounts.authenticate("alice", "strongpassword123")
    end

    test "records, lists, and deletes per-user history", %{keypair: kp} do
      {:ok, user} = Accounts.create_admin("operator", "supersecretpass1", keypair: kp)

      {:ok, h1} = Accounts.record_history(user, "graph", "https://mastodon.social/users/alice")
      {:ok, _h2} = Accounts.record_history(user, "bookmark", "https://fosstodon.org/users/kev")

      assert length(Accounts.list_history(user)) == 2
      assert [%{kind: "bookmark"}] = Accounts.list_history(user, kind: "bookmark")

      :ok = Accounts.delete_history_item(user, h1.id)
      assert length(Accounts.list_history(user)) == 1

      :ok = Accounts.clear_history(user)
      assert [] == Accounts.list_history(user)
    end

    test "list_history with unique: true returns only the latest entry per query", %{keypair: kp} do
      {:ok, user} = Accounts.create_admin("operator", "supersecretpass1", keypair: kp)

      {:ok, _} = Accounts.record_history(user, "graph", "https://mastodon.social/users/alice")
      {:ok, _} = Accounts.record_history(user, "graph", "https://fosstodon.org/users/kev")

      {:ok, latest_alice} =
        Accounts.record_history(user, "graph", "https://mastodon.social/users/alice")

      assert length(Accounts.list_history(user)) == 3

      unique_items = Accounts.list_history(user, unique: true, limit: 8)

      assert Enum.map(unique_items, & &1.query) == [
               "https://mastodon.social/users/alice",
               "https://fosstodon.org/users/kev"
             ]

      assert hd(unique_items).id == latest_alice.id
    end
  end
end
