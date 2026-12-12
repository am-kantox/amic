# End-to-end check that /v1/optout requires a signature.
#
# Run against a live server started with scripts/serve_local.exs (which installs
# a local key fetcher, since keyId cannot resolve over DNS in a dev environment).

alias AmicActivitypub.{Client, Signature}
alias AmicStore.OptOut

{:ok, _} = Application.ensure_all_started(:amic_store)

private_key = File.read!("/tmp/e2e_priv.pem")
actor_id = "https://a.example/alice"
key_id = actor_id <> "#main-key"

sign = fn path, body, date ->
  headers = %{
    "host" => "localhost",
    "date" => date,
    "digest" => Signature.digest(body)
  }

  {:ok, signature} = Signature.sign("POST", path, headers, key_id: key_id, private_key: private_key)
  {headers, signature}
end

post = fn path, body, opts ->
  {headers, signature} = sign.(path, body, Keyword.get(opts, :date, Client.http_date()))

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
  |> elem(1)
end

show = fn label, response ->
  IO.puts("#{label} -> #{response.status} #{inspect(response.body)}")
end

IO.puts("/v1/optout signature enforcement\n")

# 1. Unsigned must be refused.
unsigned =
  Req.post("http://localhost:4000/v1/optout",
    body: Jason.encode!(%{"actor" => actor_id}),
    headers: [{"content-type", "application/json"}],
    retry: false
  )
  |> elem(1)

show.("1. unsigned          ", unsigned)

# 2. Signed by self must succeed.
show.("2. signed by self    ", post.("/v1/optout", Jason.encode!(%{"actor" => actor_id}), []))
IO.puts("   registry says opted out? #{OptOut.opted_out?(actor_id)}")

# 3. Signed for someone else must be refused.
show.(
  "3. signed for other  ",
  post.("/v1/optout", Jason.encode!(%{"actor" => "https://b.example/bob"}), [])
)

# 4. Stale Date must be refused (replay protection).
stale = Client.http_date(DateTime.add(DateTime.utc_now(), -3600, :second))
show.("4. stale Date        ", post.("/v1/optout", Jason.encode!(%{"actor" => actor_id}), date: stale))

:ok = OptOut.revoke(actor_id)
IO.puts("\nDone.")
