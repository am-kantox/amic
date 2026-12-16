#!/bin/sh
# Run as root from the uploaded repository deployment files.
# Does not enable nginx, issue certificates, or start the application.
set -eu
umask 077
[ "$(id -u)" -eq 0 ] || { printf '%s\n' "Administrator privileges required" >&2; exit 1; }
cd -P -- "$(dirname -- "$0")/../.." || exit 1
id oeditus >/dev/null
id amic >/dev/null 2>&1 ||
  useradd --system --home-dir /var/lib/amic --shell /usr/sbin/nologin amic

install -o oeditus -g amic -m 2755 -d /opt/amic /opt/amic/releases
install -o oeditus -g oeditus -m 0700 -d /opt/amic/incoming
install -o root -g amic -m 0750 -d /etc/amic

fresh_identity=false
if [ ! -e /etc/amic/env ]; then
  # Refuse to replace an existing database identity with a fresh password.
  existing=$(runuser -u postgres -- psql -Atqc \
    "SELECT (SELECT count(*) FROM pg_roles WHERE rolname='amic') +
            (SELECT count(*) FROM pg_database WHERE datname='amic_prod')")
  [ "$existing" = 0 ] || { printf '%s\n' "Existing Amic database/role requires manual reconciliation" >&2; exit 1; }
  AMIC_DB_PASS=$(openssl rand -hex 32)
  export AMIC_DB_PASS
  python3 - <<'PY'
import os
import pathlib
import subprocess

password = os.environ["AMIC_DB_PASS"]
sql = (
    f"CREATE ROLE amic LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD '{password}';\n"
    "CREATE DATABASE amic_prod OWNER amic;\n"
)
result = subprocess.run(
    ["runuser", "-u", "postgres", "--", "psql", "-Xq", "-v", "ON_ERROR_STOP=1"],
    input=sql, text=True, capture_output=True,
)
if result.returncode:
    raise SystemExit("Database provisioning failed; inspect PostgreSQL state before retrying.")
template = pathlib.Path("systemd/amic.env.example").read_text()
pathlib.Path("/etc/amic/env").write_text(template.replace("CHANGE_ME", password))
PY
  unset AMIC_DB_PASS
  fresh_identity=true
fi
chown root:amic /etc/amic/env
chmod 0640 /etc/amic/env

if [ ! -e /etc/amic/actor.pem ]; then
  "$fresh_identity" || {
    printf '%s\n' "Existing deployment has lost its signing key; restore it from backup." >&2
    exit 1
  }
  openssl genrsa -traditional -out /etc/amic/actor.pem 3072
fi
chown root:amic /etc/amic/actor.pem
chmod 0640 /etc/amic/actor.pem
openssl rsa -in /etc/amic/actor.pem -check -noout >/dev/null

install -o root -g root -m 0644 systemd/amic.service /etc/systemd/system/amic.service
install -o root -g root -m 0755 ops/scripts/backup.sh /usr/local/sbin/amic-backup
install -o root -g root -m 0755 ops/scripts/replicate-backups.py /usr/local/sbin/amic-backup-replicate
install -o root -g root -m 0755 ops/scripts/enable-backup-replication.sh /usr/local/sbin/amic-backup-enable
install -o root -g root -m 0644 systemd/amic-backup.service systemd/amic-backup.timer /etc/systemd/system/
sudoers=$(mktemp)
trap 'rm -f "$sudoers"' EXIT HUP INT TERM
printf '%s\n' \
  'oeditus ALL=(root) NOPASSWD: /usr/bin/systemctl restart amic, /usr/bin/systemctl stop amic' > "$sudoers"
visudo -cf "$sudoers"
install -o root -g root -m 0440 "$sudoers" /etc/sudoers.d/amic-deploy
systemctl daemon-reload
systemctl enable amic
systemctl enable --now amic-backup.timer
printf '%s\n' "Amic account, database, signing identity and service are provisioned."
