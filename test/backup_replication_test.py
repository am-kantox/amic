"""No AWS access is needed: test upload semantics with a fake S3 client."""

from contextlib import redirect_stdout
from datetime import datetime, timezone
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "ops/scripts/replicate-backups.py"
SPEC = importlib.util.spec_from_file_location("amic_backup_replication", SCRIPT)
replication = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(replication)


class FakeS3:
    def __init__(self, fail=False):
        self.calls = []
        self.fail = fail
        self.content = None

    def upload_file(self, source, bucket, key, **kwargs):
        if self.fail:
            raise RuntimeError("simulated upload failure")
        self.content = Path(source).read_bytes()
        self.calls.append((bucket, key, kwargs))


class BackupReplicationTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.keys = tempfile.TemporaryDirectory(prefix="amic-backup-test-keys-")
        cls.identity = Path(cls.keys.name) / "identity.txt"
        subprocess.run(
            ["/usr/bin/age-keygen", "-o", str(cls.identity)],
            check=True, capture_output=True,
        )
        cls.recipient = subprocess.check_output(
            ["/usr/bin/age-keygen", "-y", str(cls.identity)]
        ).decode()

    @classmethod
    def tearDownClass(cls):
        cls.keys.cleanup()

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="amic-backup-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.recipients = self.root / "recipients.txt"
        self.recipients.write_text(self.recipient)
        self.config_path = self.root / "config.json"
        self.raw_config = {
            "bucket": "amic-backups-test",
            "region": "us-west-2",
            "prefix": "amic/",
            "account_id": "077464847320",
            "recipient_file": str(self.recipients),
        }
        self.config_path.write_text(json.dumps(self.raw_config))
        self.config = replication.load_config(self.config_path)
        self.backup = self.root / "20261215T120000Z"
        self.backup.mkdir()
        for name in replication.FILES:
            (self.backup / name).write_bytes(f"fixture for {name}".encode())

    def upload(self, client=None):
        client = client or FakeS3()
        with redirect_stdout(io.StringIO()):
            result = replication.replicate_one(self.backup, self.config, client)
        return result, client

    def test_real_encryption_round_trip_and_upload_checksum(self):
        result, client = self.upload()
        self.assertTrue(result)
        self.assertTrue(client.content.startswith(b"age-encryption.org/"))
        self.assertNotIn(b"fixture for", client.content)
        encrypted = self.root / "downloaded.age"
        decrypted = self.root / "recovered.tar"
        encrypted.write_bytes(client.content)
        subprocess.run(
            ["/usr/bin/age", "--decrypt", "-i", str(self.identity),
             "-o", str(decrypted), str(encrypted)],
            check=True, capture_output=True,
        )
        with tarfile.open(decrypted) as archive:
            self.assertEqual(set(archive.getnames()), set(replication.FILES))
            self.assertEqual(
                archive.extractfile("database.dump").read(),
                (self.backup / "database.dump").read_bytes(),
            )
        bucket, key, kwargs = client.calls[0]
        self.assertEqual(bucket, self.config["bucket"])
        self.assertEqual(key, "amic/20261215T120000Z/backup.tar.age")
        self.assertEqual(kwargs["ExtraArgs"]["ChecksumAlgorithm"], "SHA256")
        self.assertEqual(kwargs["ExtraArgs"]["ExpectedBucketOwner"], "077464847320")
        receipt = json.loads((self.backup / replication.RECEIPT).read_text())
        self.assertEqual(receipt["sha256"], replication.sha256_file(encrypted))
        self.assertEqual((self.backup / replication.RECEIPT).stat().st_mode & 0o777, 0o600)
        self.assertFalse(list(self.root.glob(".replicate-*")))

    def test_successful_receipt_makes_retries_idempotent(self):
        self.upload()
        result, client = self.upload()
        self.assertFalse(result)
        self.assertEqual(client.calls, [])

    def test_failed_upload_does_not_create_receipt_or_leave_staging(self):
        with self.assertRaises(RuntimeError):
            self.upload(FakeS3(fail=True))
        self.assertFalse((self.backup / replication.RECEIPT).exists())
        self.assertTrue((self.backup / "runtime.tar.gz").exists())
        self.assertFalse(list(self.root.glob(".replicate-*")))

    def test_failed_encryption_never_uploads(self):
        self.recipients.write_text("age1invalid\n")
        client = FakeS3()
        with self.assertRaises(RuntimeError):
            self.upload(client)
        self.assertEqual(client.calls, [])
        self.assertFalse((self.backup / replication.RECEIPT).exists())

    def test_missing_and_symlinked_source_files_are_rejected(self):
        source = self.backup / "database.dump"
        source.unlink()
        with self.assertRaises(ValueError):
            self.upload()
        source.symlink_to(self.recipients)
        with self.assertRaises(ValueError):
            self.upload()

    def test_pending_directories_and_symlinks_are_not_enumerated(self):
        (self.root / ".pending-test").mkdir()
        (self.root / "20261215T130000Z").symlink_to(self.backup)
        self.assertEqual(replication.completed_backups(self.root), [self.backup])

    def test_changed_destination_does_not_trust_a_previous_receipt(self):
        self.upload()
        for key, value in [
            ("bucket", "another-bucket"),
            ("prefix", "elsewhere/"),
            ("account_id", "123456789012"),
            ("recipient_sha256", "0" * 64),
        ]:
            config = dict(self.config, **{key: value})
            self.assertFalse(replication.is_replicated(self.backup, config))

    def test_corrupt_receipts_are_not_trusted(self):
        path = self.backup / replication.RECEIPT
        for content in ["not JSON", "{}", "null", "[]"]:
            path.write_text(content)
            self.assertFalse(replication.is_replicated(self.backup, self.config))

    def test_retention_never_prunes_pending_backups(self):
        now = datetime(2027, 2, 1, tzinfo=timezone.utc)
        replication.prune_replicated(self.root, self.config, 30, now=now)
        self.assertTrue(self.backup.exists())
        self.upload()
        replication.prune_replicated(self.root, self.config, 30, now=now)
        self.assertFalse(self.backup.exists())

    def test_retention_preserves_recent_successful_copies(self):
        self.upload()
        replication.prune_replicated(
            self.root, self.config, 30,
            now=datetime(2026, 12, 16, tzinfo=timezone.utc),
        )
        self.assertTrue(self.backup.exists())

    def test_invalid_configuration_and_private_recipients_are_rejected(self):
        for key, value in [("bucket", "https://bad"), ("prefix", "../"),
                           ("region", ""), ("account_id", "invalid")]:
            config = dict(self.raw_config, **{key: value})
            self.config_path.write_text(json.dumps(config))
            with self.assertRaises(ValueError):
                replication.load_config(self.config_path)
        self.config_path.write_text(json.dumps(self.raw_config))
        self.recipients.write_text("AGE-SECRET-KEY-test\n")
        with self.assertRaises(ValueError):
            replication.load_config(self.config_path)

    def test_static_aws_credentials_are_rejected(self):
        class Session:
            def get_credentials(self):
                return type("Credentials", (), {"method": "env"})()

        # Minimal import stand-ins keep this test independent of boto3.
        import sys
        import types
        modules = {
            "boto3": types.ModuleType("boto3"),
            "boto3.s3": types.ModuleType("boto3.s3"),
            "boto3.s3.transfer": types.ModuleType("boto3.s3.transfer"),
            "botocore": types.ModuleType("botocore"),
            "botocore.config": types.ModuleType("botocore.config"),
        }
        modules["boto3"].Session = lambda **_: Session()
        modules["boto3.s3.transfer"].TransferConfig = object
        modules["botocore.config"].Config = object
        with patch.dict(sys.modules, modules):
            with self.assertRaisesRegex(RuntimeError, "instance IAM role"):
                replication.make_client(self.config)

    def test_nested_aws_failure_is_reported_without_dumping_exception_text(self):
        class ClientError(Exception):
            response = {"Error": {"Code": "AccessDenied"}}

        inner = ClientError("this text must not be logged")
        outer = RuntimeError("upload wrapper")
        outer.__context__ = inner
        self.assertEqual(replication.failure_code(outer), "AccessDenied")


if __name__ == "__main__":
    unittest.main()
