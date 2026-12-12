# End-to-end inbox test over real HTTP.
#
# Starts nothing itself: run against a live server (`mix run --no-halt`) and
# this script signs a real request and posts it to /inbox.

alias AmicActivitypub.{Client, Signature}
alias AmicStore.{OptOut, Repo}

{:ok, _} = Application.ensure_all_started(:amic_store)

key_path = "/tmp/e2e_priv.pem"
private_key = File.read!(key_path)

# The server was started by scripts/serve_local.exs with the matching public key
# already installed as its key fetcher.
actor_id = "https://a.example/alice"
key_id = actor_id <> "#main-key"

post_signed = fn path, body ->
  uri = URI.parse("http://localhost:4000" <> path)

  headers = %{
    "host" => uri.host,
    "date" => Client.http_date(),
    "digest" => Signature.digest(body)
  }

  {:ok, signature} = Signature.sign("POST", path, headers, key_id: key_id, private_key: private_key)

  Req.post("http://localhost:4000" <> path,
    body: body,
    headers: [
      {"content-type", "application/activity+json"},
      {"date", headers["date"]},
      {"digest", headers["digest"]},
      {"signature", signature}
    ],
    retry: false
  )
end

show = fn label, response ->
  IO.puts("#{label} -> #{response.status} #{inspect(response.body)}")
end

IO.puts("Inbox end-to-end\n")

# 1. Unsigned request must be refused.
unsigned =
  Req.post("http://localhost:4000/inbox",
    body: ~s({"type":"Follow"}),
    headers: [{"content-type", "application/activity+json"}],
    retry: false
  )

show.("1. unsigned        ", elem(unsigned, 1))

# 2. Signed Follow must be accepted.
show.("2. signed Follow   ", elem(post_signed.("/inbox", ~s({"type":"Follow"})), 1))

# 3. Signed opt-out for self must be accepted.
optout_body =
  Jason.encode!(%{
    "type" => "Create",
    "actor" => actor_id,
    "object" => %{"type" => "amic:OptOut", "actor" => actor_id}
  })

show.("3. signed opt-out  ", elem(post_signed.("/inbox", optout_body), 1))
IO.puts("   registry says opted out? #{OptOut.opted_out?(actor_id)}")

# 4. Signed opt-out for someone else must be refused.
spoof_body =
  Jason.encode!(%{
    "type" => "Create",
    "actor" => actor_id,
    "object" => %{"type" => "amic:OptOut", "actor" => "https://b.example/bob"}
  })

show.("4. spoofed opt-out ", elem(post_signed.("/inbox", spoof_body), 1))

# Clean up.
:ok = OptOut.revoke(actor_id)

_ = Repo
IO.puts("\nDone.")
