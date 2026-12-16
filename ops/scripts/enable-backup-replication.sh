#!/bin/sh
# Activate automatic off-host replication only after the first upload succeeds.
set -eu
umask 077
[ "$(id -u)" -eq 0 ] || exit 1
test -s /etc/amic-backup/config.json
test -s /etc/amic-backup/recipients.txt
/usr/local/sbin/amic-backup-replicate
install -m 0600 -o root -g root /dev/null /etc/amic-backup/enabled
printf '%s\n' "Encrypted S3 replication is enabled for subsequent daily backups."
