#!/bin/sh
# Expects an empty disposable PostgreSQL database via AMIC_DB_*.
set -eu
release=${1:-_build/prod/rel/amic}
temporary=$(mktemp -d)
pid=""
cleanup() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf -- "$temporary"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
openssl genrsa -traditional -out "$temporary/actor.pem" 2048
export AMIC_PRIVATE_KEY_PATH="$temporary/actor.pem"
export AMIC_ACTOR_ID=https://amic.release.test/actor
export AMIC_PORT=14000
export RELEASE_DISTRIBUTION=none
export ERL_FLAGS="+S 2:2 +SDcpu 1 +SDio 1"
"$release/bin/migrate"
"$release/bin/server" > "$temporary/server.log" 2>&1 &
pid=$!
attempt=0
until curl -fsS -o /dev/null "http://127.0.0.1:$AMIC_PORT/ready"; do
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 30 ] || ! kill -0 "$pid" 2>/dev/null; then
    printf '%s\n' "Production release failed readiness; server log follows." >&2
    /bin/cat "$temporary/server.log" >&2
    exit 1
  fi
  sleep 1
done
curl -fsS "http://127.0.0.1:$AMIC_PORT/actor" |
  python3 -c 'import json,sys; d=json.load(sys.stdin); a="https://amic.release.test/actor"; assert d["id"] == a and d["publicKey"]["id"] == a+"#main-key" and d["publicKey"]["owner"] == a'
printf '%s\n' "Production release migrations, readiness and public signing identity passed."
