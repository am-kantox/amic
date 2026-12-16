#!/usr/bin/env python3
"""Decrypt and validate a downloaded backup without displaying secret content."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile


def verify(encrypted, identity, expected_sha256=None):
    if expected_sha256:
        with encrypted.open("rb") as source:
            actual = hashlib.file_digest(source, "sha256").hexdigest()
        if actual != expected_sha256:
            raise ValueError("Encrypted backup SHA-256 does not match its receipt/metadata")

    # TemporaryDirectory is mode 0700; never extract arbitrary archive paths.
    with tempfile.TemporaryDirectory(prefix="amic-restore-check-") as directory:
        decrypted = Path(directory) / "backup.tar"
        subprocess.run(
            ["/usr/bin/age", "--decrypt", "-i", str(identity),
             "-o", str(decrypted), str(encrypted)],
            check=True, capture_output=True, timeout=900,
        )
        decrypted.chmod(0o600)
        with tarfile.open(decrypted) as archive:
            members = archive.getmembers()
            if sorted(member.name for member in members) != [
                "database.dump", "release", "runtime.tar.gz"
            ] or not all(member.isfile() for member in members):
                raise ValueError("Unexpected backup archive structure")
            database = Path(directory) / "database.dump"
            with database.open("xb") as output:
                os.chmod(database, 0o600)
                shutil.copyfileobj(archive.extractfile("database.dump"), output)
            subprocess.run(
                ["pg_restore", "--list", str(database)],
                check=True, capture_output=True, timeout=120,
            )
            with tarfile.open(fileobj=archive.extractfile("runtime.tar.gz"), mode="r:gz") as runtime:
                for name in ("amic/env", "amic/actor.pem"):
                    if not runtime.getmember(name).isfile():
                        raise ValueError("Runtime archive is missing a required regular file")
        print("Recovery verified: age decryption, PostgreSQL dump, runtime configuration and signing key.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--identity", type=Path, required=True)
    parser.add_argument("--sha256")
    arguments = parser.parse_args()
    try:
        verify(arguments.archive, arguments.identity, arguments.sha256)
    except Exception as error:
        # Suppress subprocess diagnostics that might include sensitive paths.
        raise SystemExit(f"Recovery validation failed: {type(error).__name__}") from None
