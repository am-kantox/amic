#!/usr/bin/python3
"""Encrypt completed Amic backups and replicate them through the EC2 IAM role."""

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


BACKUP_NAME = re.compile(r"^\d{8}T\d{6}Z$")
FILES = ("database.dump", "runtime.tar.gz", "release")
RECEIPT = "replicated.json"


def load_config(path):
    config = json.loads(Path(path).read_text())
    patterns = {
        "bucket": r"[a-z0-9][a-z0-9-]{1,61}[a-z0-9]",
        "region": r"[a-z]{2}(?:-gov)?-[a-z]+-\d",
        "prefix": r"(?:[A-Za-z0-9_-]+/)+",
        "account_id": r"\d{12}",
    }
    for key, pattern in patterns.items():
        if not isinstance(config.get(key), str) or not re.fullmatch(pattern, config[key]):
            raise ValueError(f"Invalid replication configuration field: {key}")
    recipient = Path(config["recipient_file"])
    if not recipient.is_absolute() or recipient.is_symlink() or not recipient.is_file():
        raise ValueError("recipient_file must be an absolute regular file")
    recipients = [
        line.strip() for line in recipient.read_text().splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]
    if not recipients or any(not re.fullmatch(r"age1[0-9a-z]+", value) for value in recipients):
        raise ValueError("recipient_file must contain only public age recipients")
    config["recipient_sha256"] = hashlib.sha256(recipient.read_bytes()).hexdigest()
    return config


def object_key(backup, config):
    return f"{config['prefix']}{backup.name}/backup.tar.age"


def is_replicated(backup, config):
    try:
        receipt_path = backup / RECEIPT
        if receipt_path.is_symlink():
            return False
        receipt = json.loads(receipt_path.read_text())
        return (
            receipt["bucket"] == config["bucket"]
            and receipt["account_id"] == config["account_id"]
            and receipt["key"] == object_key(backup, config)
            and receipt["recipient_sha256"] == config["recipient_sha256"]
            and re.fullmatch(r"[0-9a-f]{64}", receipt["sha256"]) is not None
            and isinstance(receipt["bytes"], int)
            and receipt["bytes"] > 0
        )
    except (OSError, ValueError, KeyError, TypeError):
        return False


def completed_backups(root):
    return sorted(
        path for path in root.iterdir()
        if BACKUP_NAME.fullmatch(path.name) and path.is_dir() and not path.is_symlink()
    )


def encrypt_backup(backup, destination, config):
    for filename in FILES:
        path = backup / filename
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Incomplete backup: {backup.name}")
    with destination.open("xb") as output:
        os.chmod(destination, 0o600)
        archive = subprocess.Popen(
            ["tar", "-C", str(backup), "-cf", "-", *FILES],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        encryption = None
        try:
            encryption = subprocess.Popen(
                ["/usr/bin/age", "-R", config["recipient_file"]],
                stdin=archive.stdout, stdout=output, stderr=subprocess.DEVNULL,
            )
            archive.stdout.close()
            encryption.wait(timeout=900)
            archive.wait(timeout=30)
            if encryption.returncode or archive.returncode:
                raise RuntimeError("Backup encryption failed; no object was uploaded")
        finally:
            for process in (encryption, archive):
                if process is not None and process.poll() is None:
                    process.kill()
                    process.wait()
            if archive.stdout is not None:
                archive.stdout.close()


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as content:
        for chunk in iter(lambda: content.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def replicate_one(backup, config, client, transfer_config=None):
    if is_replicated(backup, config):
        return False
    with tempfile.TemporaryDirectory(prefix=".replicate-", dir=backup.parent) as temporary:
        encrypted = Path(temporary) / "backup.tar.age"
        encrypt_backup(backup, encrypted, config)
        digest = sha256_file(encrypted)
        key = object_key(backup, config)
        client.upload_file(
            str(encrypted), config["bucket"], key,
            ExtraArgs={
                "ServerSideEncryption": "AES256",
                "ExpectedBucketOwner": config["account_id"],
                "ChecksumAlgorithm": "SHA256",
                "ContentType": "application/octet-stream",
                "Metadata": {"sha256": digest, "amic-backup": backup.name},
            },
            Config=transfer_config,
        )
        receipt = {
            "bucket": config["bucket"],
            "account_id": config["account_id"],
            "key": key,
            "sha256": digest,
            "bytes": encrypted.stat().st_size,
            "recipient_sha256": config["recipient_sha256"],
            "uploaded_at": datetime.now(timezone.utc).isoformat(),
        }
        descriptor, pending = tempfile.mkstemp(prefix=".receipt-", dir=backup)
        try:
            with os.fdopen(descriptor, "w") as output:
                json.dump(receipt, output, sort_keys=True)
                output.write("\n")
                output.flush()
                os.fsync(output.fileno())
            os.replace(pending, backup / RECEIPT)
        finally:
            Path(pending).unlink(missing_ok=True)
        print(f"Replicated {backup.name} to s3://{config['bucket']}/{key}", flush=True)
    return True


def prune_replicated(root, config, days, now=None):
    now = now or datetime.now(timezone.utc)
    for backup in completed_backups(root):
        timestamp = datetime.strptime(backup.name, "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc)
        if (now - timestamp).total_seconds() > days * 86400 and is_replicated(backup, config):
            shutil.rmtree(backup)


def make_client(config):
    # Import lazily so unit tests need no AWS SDK or credentials.
    import boto3
    from boto3.s3.transfer import TransferConfig
    from botocore.config import Config

    session = boto3.Session(region_name=config["region"])
    credentials = session.get_credentials()
    if credentials is None or credentials.method != "iam-role":
        raise RuntimeError("Replication requires the EC2 instance IAM role, not static credentials")
    client = session.client(
        "s3",
        config=Config(
            connect_timeout=10, read_timeout=60,
            retries={"mode": "standard", "total_max_attempts": 4},
        ),
    )
    transfer = TransferConfig(
        multipart_threshold=16 * 1024 * 1024,
        multipart_chunksize=16 * 1024 * 1024,
        max_concurrency=2,
    )
    return client, transfer


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", default="/etc/amic-backup/config.json")
    parser.add_argument("--root", default="/var/backups/amic")
    parser.add_argument("--prune-days", type=int, default=30)
    args = parser.parse_args()
    if os.geteuid() != 0:
        raise RuntimeError("Replication must run as root")
    if args.prune_days < 1:
        raise ValueError("Retention must be at least one day")
    root = Path(args.root)
    if root.is_symlink() or not root.is_dir():
        raise ValueError("Backup root must be a real directory")

    import fcntl
    with (root / ".replication.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        config = load_config(args.config)
        client, transfer = make_client(config)
        for backup in completed_backups(root):
            replicate_one(backup, config, client, transfer)
        prune_replicated(root, config, args.prune_days)


def failure_code(error):
    current = error
    seen = set()
    while current is not None and id(current) not in seen:
        seen.add(id(current))
        code = getattr(current, "response", {}).get("Error", {}).get("Code")
        if code:
            return code
        current = current.__cause__ or current.__context__
    return type(error).__name__


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Never dump request/credential objects or backup content into logs.
        code = failure_code(error)
        print(f"Amic backup replication failed: {code}. No pending backup was pruned.", file=sys.stderr)
        sys.exit(1)
