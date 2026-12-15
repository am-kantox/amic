#!/bin/sh
# Usage: deploy-release.sh <release_id> [deploy_root] [readiness_url]
# Optional paths support isolated tests; production uses the defaults.
set -eu
umask 022

[ "$#" -ge 1 ] && [ "$#" -le 3 ] || { printf '%s\n' "Expected a release ID" >&2; exit 2; }
release_id=$1
deploy_root=${2:-/opt/amic}
readiness_url=${3:-http://127.0.0.1:4000/ready}
case "$release_id" in
  ""|*[!a-zA-Z0-9_-]*) printf '%s\n' "Invalid release ID" >&2; exit 2 ;;
esac
case "$deploy_root" in
  /*) ;;
  *) printf '%s\n' "Deployment root must be absolute" >&2; exit 2 ;;
esac

exec 9>"$deploy_root/.deploy.lock"
flock -n 9 || { printf '%s\n' "Another deployment is running" >&2; exit 1; }
release_dir="$deploy_root/releases/$release_id"
staging="$deploy_root/incoming/$release_id"
current="$deploy_root/current"
temporary="$deploy_root/.current-$release_id"
previous=""

if [ -L "$current" ]; then
  previous=$(readlink -f "$current")
  case "$previous" in
    "$deploy_root"/releases/*) ;;
    *) printf '%s\n' "Previous release is outside deployment root" >&2; exit 1 ;;
  esac
elif [ -e "$current" ]; then
  printf '%s\n' "Current must be a symlink" >&2
  exit 1
fi

mkdir "$release_dir"
tar --no-same-owner -xzf "$staging/amic-release.tar.gz" -C "$release_dir"
for executable in amic migrate server; do
  test -x "$release_dir/bin/$executable"
done
touch "$release_dir"

check_health() {
  attempt=0
  while [ "$attempt" -lt 15 ]; do
    if systemctl is-active --quiet amic &&
      curl --connect-timeout 2 --max-time 5 -fsS -o /dev/null "$readiness_url"; then
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 2
  done
  return 1
}

rollback() {
  trap - EXIT HUP INT TERM
  printf '%s\n' "Deployment failed; restoring the previous release."
  if [ -n "$previous" ]; then
    ln -sfn "$previous" "$temporary"
    mv -Tf "$temporary" "$current"
    if sudo -n /usr/bin/systemctl restart amic && check_health; then
      printf '%s\n' "Previous release restored. Database migrations were not reverted."
    else
      printf '%s\n' "CRITICAL: rollback could not restore a healthy service." >&2
    fi
  else
    sudo -n /usr/bin/systemctl stop amic || true
    printf '%s\n' "No previous release; service stopped. Inspect logs before retrying." >&2
  fi
  exit 1
}

ln -s "$release_dir" "$temporary"
trap rollback EXIT
trap 'exit 1' HUP INT TERM
mv -Tf "$temporary" "$current"
sudo -n /usr/bin/systemctl restart amic
check_health
trap - EXIT HUP INT TERM
printf '%s\n' "Amic release $release_id is ready."

rm -f "$staging/amic-release.tar.gz" "$staging/deploy-release.sh"
rmdir "$staging"

# Release IDs contain no whitespace. Only prune directories inside releases.
# shellcheck disable=SC2012
ls -1dt "$deploy_root"/releases/*/ |
  {
    count=0
    while IFS= read -r candidate; do
      count=$((count + 1))
      candidate=${candidate%/}
      if [ "$count" -gt 5 ] &&
        [ "$candidate" != "$release_dir" ] &&
        [ "$candidate" != "$previous" ]; then
        rm -rf -- "$candidate"
      fi
    done
  }
