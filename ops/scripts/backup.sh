#!/bin/sh
# Root-only local recovery copy, with optional encrypted off-host replication.
set -eu
umask 077
[ "$(id -u)" -eq 0 ] || exit 1
install -d -o root -g root -m 0700 /var/backups/amic
exec 9>/var/backups/amic/.backup.lock
flock -n 9 || exit 1
destination=$(mktemp -d /var/backups/amic/.pending-XXXXXXXX)
cleanup() {
  if [ -d "$destination" ]; then
    rm -rf -- "$destination"
  fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
runuser -u postgres -- pg_dump -Fc amic_prod > "$destination/database.dump"
tar -czf "$destination/runtime.tar.gz" -C /etc amic
readlink -f /opt/amic/current > "$destination/release"
completed="/var/backups/amic/$(date -u +%Y%m%dT%H%M%SZ)"
test ! -e "$completed" || {
  printf '%s\n' "A completed backup already exists for this timestamp." >&2
  exit 1
}
mv -T "$destination" "$completed"
if [ -f /etc/amic-backup/config.json ]; then
  if [ -f /etc/amic-backup/enabled ]; then
    # Upload failures fail this systemd run and preserve pending local copies.
    /usr/local/sbin/amic-backup-replicate
  else
    printf '%s\n' "Off-host replication awaits activation; unreplicated backups are retained." >&2
  fi
else
  # Local-only installations retain their existing 30-day policy.
  find /var/backups/amic -mindepth 1 -maxdepth 1 -type d ! -name '.pending-*' \
    ! -name '.replicate-*' -mtime +30 -exec rm -rf -- {} +
fi
