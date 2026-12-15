#!/bin/sh
# Root-only local recovery copy; replicate /var/backups/amic off-host separately.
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
mv "$destination" "/var/backups/amic/$(date -u +%Y%m%dT%H%M%SZ)"
# Keep 30 days; never traverse symlinks or delete the backup root.
find /var/backups/amic -mindepth 1 -maxdepth 1 -type d ! -name '.pending-*' \
  -mtime +30 -exec rm -rf -- {} +
