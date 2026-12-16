defmodule AmicApi.ActorIdTest do
  use AmicStore.DataCase, async: false

  alias AmicApi.ActorId
  alias AmicStore.{Actor, Repo}

  describe "normalize_url/1" do
    test "normalizes scheme/host casing, trailing slashes, and fragments" do
      assert ActorId.normalize_url("  HTTPS://MASTODON.SOCIAL/users/mudasobwa/  ") ==
               "https://mastodon.social/users/mudasobwa"

      assert ActorId.normalize_url("https://mastodon.social/@mudasobwa/#profile") ==
               "https://mastodon.social/@mudasobwa"
    end

    test "converts Fediverse handles to HTTPS URLs" do
      assert ActorId.normalize_url("@mudasobwa@mastodon.social") ==
               "https://mastodon.social/@mudasobwa"

      assert ActorId.normalize_url("mudasobwa@mastodon.social") ==
               "https://mastodon.social/@mudasobwa"

      assert ActorId.normalize_url("acct:mudasobwa@MASTODON.SOCIAL") ==
               "https://mastodon.social/@mudasobwa"

      assert ActorId.normalize_url("!elixir@lemmy.world") ==
               "https://lemmy.world/c/elixir"
    end

    test "rewrites cross-instance remote profile URLs to the home instance" do
      assert ActorId.normalize_url("https://fosstodon.org/@mudasobwa@mastodon.social") ==
               "https://mastodon.social/@mudasobwa"

      assert ActorId.normalize_url("https://fosstodon.org/users/mudasobwa@mastodon.social") ==
               "https://mastodon.social/@mudasobwa"

      assert ActorId.normalize_url("https://lemmy.ml/u/alice@lemmy.world") ==
               "https://lemmy.world/u/alice"

      assert ActorId.normalize_url("https://lemmy.ml/c/elixir@lemmy.world") ==
               "https://lemmy.world/c/elixir"

      assert ActorId.normalize_url("https://kbin.social/m/elixir@fedia.io") ==
               "https://fedia.io/m/elixir"
    end
  end

  describe "extract_handle/1" do
    test "extracts {host, username} for well-known Fediverse server formats" do
      cases = [
        {"@mudasobwa@mastodon.social", {"mastodon.social", "mudasobwa"}},
        {"mudasobwa@mastodon.social", {"mastodon.social", "mudasobwa"}},
        {"acct:mudasobwa@mastodon.social", {"mastodon.social", "mudasobwa"}},
        {"!elixir@lemmy.world", {"lemmy.world", "elixir"}},
        {"https://mastodon.social/@mudasobwa", {"mastodon.social", "mudasobwa"}},
        {"https://mastodon.social/@mudasobwa/", {"mastodon.social", "mudasobwa"}},
        {"https://mastodon.social/users/mudasobwa", {"mastodon.social", "mudasobwa"}},
        {"https://fosstodon.org/@mudasobwa@mastodon.social", {"mastodon.social", "mudasobwa"}},
        {"https://misskey.io/@syuilo", {"misskey.io", "syuilo"}},
        {"https://lemmy.world/u/alice", {"lemmy.world", "alice"}},
        {"https://lemmy.world/c/elixir", {"lemmy.world", "elixir"}},
        {"https://kbin.social/m/programming", {"kbin.social", "programming"}},
        {"https://friends.deko.cloud/profile/shuro", {"friends.deko.cloud", "shuro"}},
        {"https://peertube.social/accounts/bob", {"peertube.social", "bob"}},
        {"https://peertube.social/a/bob", {"peertube.social", "bob"}},
        {"https://peertube.social/video-channels/elixir", {"peertube.social", "elixir"}},
        {"https://bookwyrm.social/user/carol", {"bookwyrm.social", "carol"}},
        {"https://hub.example/channel/dave", {"hub.example", "dave"}},
        {"https://blog.example/author/eve", {"blog.example", "eve"}},
        {"https://pixelfed.social/Sad_axolotl", {"pixelfed.social", "Sad_axolotl"}},
        {"https://write.as/frank", {"write.as", "frank"}}
      ]

      for {input, expected} <- cases do
        assert {:ok, ^expected} = ActorId.extract_handle(input), "failed for #{inspect(input)}"
      end
    end

    test "rejects reserved root paths and invalid inputs" do
      assert :error = ActorId.extract_handle("https://mastodon.social/explore")
      assert :error = ActorId.extract_handle("https://mastodon.social/robots.txt")
      assert :error = ActorId.extract_handle("not-a-handle")
      assert :error = ActorId.extract_handle("")
      assert :error = ActorId.extract_handle(nil)
    end
  end

  describe "resolve/1" do
    test "resolves Mastodon /@user, handle, trailing slash, and remote profile URL to canonical ap_id" do
      {:ok, actor} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://mastodon.social/users/mudasobwa",
            host: "mastodon.social",
            preferred_username: "mudasobwa",
            discoverable: true
          })
        )

      for input <- [
            "https://mastodon.social/users/mudasobwa",
            "https://mastodon.social/users/mudasobwa/",
            "https://MASTODON.SOCIAL/users/mudasobwa",
            "https://mastodon.social/@mudasobwa",
            "https://mastodon.social/@mudasobwa/",
            "https://fosstodon.org/@mudasobwa@mastodon.social",
            "@mudasobwa@mastodon.social",
            "mudasobwa@mastodon.social",
            "acct:mudasobwa@mastodon.social"
          ] do
        assert {:ok, resolved} = ActorId.resolve(input), "failed to resolve #{inspect(input)}"
        assert resolved.id == actor.id
        assert resolved.ap_id == "https://mastodon.social/users/mudasobwa"
      end
    end

    test "resolves Misskey-style opaque ap_id via (host, preferred_username)" do
      {:ok, actor} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://misskey.io/users/7rkrarq81i",
            host: "misskey.io",
            preferred_username: "syuilo",
            discoverable: true
          })
        )

      assert {:ok, resolved} = ActorId.resolve("https://misskey.io/@syuilo")
      assert resolved.id == actor.id
      assert resolved.ap_id == "https://misskey.io/users/7rkrarq81i"

      assert {:ok, resolved} = ActorId.resolve("@syuilo@misskey.io")
      assert resolved.id == actor.id
    end

    test "resolves stub actors without preferred_username via candidate canonical ap_ids" do
      {:ok, actor} =
        Repo.insert(
          Actor.changeset(%Actor{}, %{
            ap_id: "https://mastodon.social/users/stubuser",
            host: "mastodon.social",
            preferred_username: nil,
            discoverable: true
          })
        )

      assert {:ok, resolved} = ActorId.resolve("https://mastodon.social/@stubuser")
      assert resolved.id == actor.id
    end

    test "resolves Friendica, Lemmy, PeerTube, BookWyrm, and Pixelfed actors" do
      actors = [
        {"https://friends.deko.cloud/profile/shuro", "friends.deko.cloud", "shuro",
         ["https://friends.deko.cloud/@shuro", "@shuro@friends.deko.cloud"]},
        {"https://lemmy.world/u/alice", "lemmy.world", "alice",
         [
           "https://lemmy.world/@alice",
           "https://lemmy.ml/u/alice@lemmy.world",
           "@alice@lemmy.world"
         ]},
        {"https://lemmy.world/c/elixir", "lemmy.world", "elixir",
         ["!elixir@lemmy.world", "https://lemmy.ml/c/elixir@lemmy.world"]},
        {"https://peertube.social/accounts/bob", "peertube.social", "bob",
         ["https://peertube.social/a/bob", "https://peertube.social/@bob", "@bob@peertube.social"]},
        {"https://bookwyrm.social/user/carol", "bookwyrm.social", "carol",
         ["https://bookwyrm.social/@carol", "@carol@bookwyrm.social"]},
        {"https://pixelfed.social/users/Sad_axolotl", "pixelfed.social", "Sad_axolotl",
         ["https://pixelfed.social/Sad_axolotl", "https://pixelfed.social/@sad_axolotl"]}
      ]

      for {ap_id, host, username, aliases} <- actors do
        {:ok, inserted} =
          Repo.insert(
            Actor.changeset(%Actor{}, %{
              ap_id: ap_id,
              host: host,
              preferred_username: username,
              discoverable: true
            })
          )

        for alias_input <- aliases do
          assert {:ok, resolved} = ActorId.resolve(alias_input),
                 "failed to resolve #{inspect(alias_input)} -> #{ap_id}"

          assert resolved.id == inserted.id
        end
      end
    end
  end
end
