"""Real SQL integration; opt in with TEST_RUNPOD_DB_URL pointing at a disposable DB."""
import os
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import MagicMock, patch

import psycopg
import requests
from psycopg import sql

os.environ.setdefault("PUBLIC_ORIGIN", "https://app.example.com")

import runpod_dispatcher as dispatch
import scan_jobs


@unittest.skipUnless(os.environ.get("TEST_RUNPOD_DB_URL"), "requires disposable PostgreSQL")
class DatabaseTests(unittest.TestCase):
    def setUp(self):
        self.conn = psycopg.connect(os.environ["TEST_RUNPOD_DB_URL"], autocommit=True)
        self.schema = "test_runpod_" + uuid.uuid4().hex
        self.conn.execute(sql.SQL("CREATE SCHEMA {}").format(sql.Identifier(self.schema)))
        self.conn.execute(sql.SQL("SET search_path TO {}").format(sql.Identifier(self.schema)))
        self.conn.execute('''CREATE TABLE scan_job (id TEXT PRIMARY KEY, status TEXT DEFAULT 'Pending',
            "imagePaths" TEXT[], progress INT DEFAULT 0, "glbPath" TEXT, error TEXT,
            "createdAt" TIMESTAMPTZ DEFAULT now(), "updatedAt" TIMESTAMPTZ DEFAULT now())''')
        migration = Path(__file__).parents[1] / "web/zenstack/migrations/20261119000000_runpod_dispatch/migration.sql"
        self.conn.execute(migration.read_text())
        self.conn.execute("ALTER TABLE scan_runpod_dispatch DROP CONSTRAINT scan_runpod_dispatch_job_id_fkey")
        self.conn.execute("ALTER TABLE scan_runpod_dispatch ADD COLUMN cancelled_at TIMESTAMPTZ")
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.session = MagicMock()
        self.session.post.return_value.status_code = 200
        self.session.post.return_value.json.return_value = {"id": "remote-1"}
        self.session.get.return_value.status_code = 200
        self.session.get.return_value.json.return_value = {"status": "IN_QUEUE"}

    def tearDown(self):
        self.conn.execute(sql.SQL("DROP SCHEMA {} CASCADE").format(sql.Identifier(self.schema)))
        self.conn.close()
        self.tmp.cleanup()

    def add(self, job_id):
        self.conn.execute('INSERT INTO scan_job(id,"imagePaths") VALUES (%s,%s)', (job_id, [f"{job_id}/{i}.jpg" for i in range(3)]))

    def tick(self):
        dispatch.tick(self.conn, self.root, "test-endpoint", "s" * 32, self.session)

    def test_claims_max_three_and_restart_polls_without_resubmit(self):
        for i in range(4): self.add(f"job-{i}")
        self.tick()
        self.assertEqual(self.session.post.call_count, 3)
        self.assertEqual(self.conn.execute("SELECT count(*) FROM scan_runpod_dispatch").fetchone()[0], 3)
        self.tick()
        self.assertEqual(self.session.post.call_count, 3)
        self.assertEqual(self.session.get.call_count, 3)

    def test_lost_submission_response_is_durable_and_not_retried(self):
        self.add("job")
        self.session.post.side_effect = requests.Timeout()
        self.tick()
        self.assertEqual(self.conn.execute("SELECT remote_id FROM scan_runpod_dispatch").fetchone(), (None,))
        self.tick()
        self.assertEqual(self.session.post.call_count, 1)
        self.conn.execute("UPDATE scan_runpod_dispatch SET expires_at=now()-interval '2 minutes'")
        self.tick()
        self.assertEqual(self.conn.execute("SELECT status FROM scan_job").fetchone(), ("Failed",))

    def test_definite_rejection_fails_immediately(self):
        self.add("job")
        self.session.post.return_value.status_code = 401
        self.tick()
        self.assertEqual(self.conn.execute("SELECT status FROM scan_job").fetchone(), ("Failed",))

    def test_a_failed_job_stores_the_reason_for_the_player(self):
        self.add("job")
        self.tick()
        self.session.get.return_value.json.return_value = {
            "status": "FAILED", "error": '{"user_message": "Photo 3 could not be read."}',
        }
        self.tick()
        self.assertEqual(
            self.conn.execute("SELECT status,error FROM scan_job").fetchone(),
            ("Failed", "Photo 3 could not be read."),
        )

    def test_start_timeout_cancels_remote_job(self):
        self.add("job")
        self.tick()
        self.conn.execute("UPDATE scan_runpod_dispatch SET created_at=now()-interval '4 minutes'")
        self.tick()
        self.assertEqual(self.conn.execute("SELECT status FROM scan_job").fetchone(), ("Failed",))
        self.assertIn("/cancel/remote-1", self.session.post.call_args.args[0])

    def test_running_status_advances_past_startup_even_without_numeric_progress(self):
        self.add("job")
        self.tick()
        self.session.get.return_value.json.return_value = {"status": "IN_PROGRESS", "output": {"progress": "loading"}}
        self.tick()
        self.assertEqual(self.conn.execute("SELECT status,progress FROM scan_job").fetchone(), ("Processing", 5))
        self.conn.execute("UPDATE scan_runpod_dispatch SET created_at=now()-interval '4 minutes'")
        self.tick()
        self.assertEqual(self.conn.execute("SELECT status FROM scan_job").fetchone(), ("Processing",))

    def test_deleted_scan_retains_remote_id_and_retries_cancel(self):
        self.add("job")
        self.tick()
        self.conn.execute("DELETE FROM scan_job")
        self.session.post.side_effect = requests.Timeout()
        self.tick()
        self.assertEqual(self.conn.execute("SELECT remote_id,cancelled_at FROM scan_runpod_dispatch").fetchone(), ("remote-1", None))
        self.session.post.side_effect = None
        self.tick()
        self.assertIsNotNone(self.conn.execute("SELECT cancelled_at FROM scan_runpod_dispatch").fetchone()[0])

    def test_cancel_after_a_lost_submission_removes_the_folder_once(self):
        self.add("job")
        self.session.post.side_effect = requests.Timeout()
        self.tick()
        (self.root / "job").mkdir()
        (self.root / "job" / "0.jpg").write_bytes(b"original")
        self.conn.execute("UPDATE scan_job SET status='Cancelled'")
        self.session.post.side_effect = None
        self.tick()
        self.assertFalse((self.root / "job").exists())
        self.assertIsNotNone(self.conn.execute("SELECT cancelled_at FROM scan_runpod_dispatch").fetchone()[0])
        # One submission attempt, and no cancel request for a job with no remote ID.
        self.assertEqual(self.session.post.call_count, 1)

    def test_delete_during_submit_preserves_cancellation(self):
        self.add("job")
        response = self.session.post.return_value
        def delete_during_submit(*args, **kwargs):
            self.conn.execute("DELETE FROM scan_job")
            return response
        self.session.post.side_effect = delete_during_submit
        self.tick()
        self.session.post.side_effect = None
        self.tick()
        self.assertIn("/cancel/remote-1", self.session.post.call_args.args[0])

    def test_cancel_during_status_poll_cannot_update_progress(self):
        self.add("job")
        self.tick()
        response = self.session.get.return_value
        response.json.return_value = {"status": "IN_PROGRESS", "output": {"progress": 50}}
        def cancel_during_poll(*args, **kwargs):
            self.conn.execute("UPDATE scan_job SET status='Cancelled'")
            return response
        self.session.get.side_effect = cancel_during_poll
        self.tick()
        self.assertEqual(self.conn.execute("SELECT status,progress FROM scan_job").fetchone(), ("Cancelled", 1))

    def test_receipt_publishes_and_removes_only_originals(self):
        import hashlib
        import json
        self.add("job")
        self.tick()
        folder = self.root / "job"
        folder.mkdir()
        for i in range(3): (folder / f"{i}.jpg").write_bytes(b"original")
        (folder / "model.glb").write_bytes(b"glTFmodel")
        (folder / "preview.png").write_bytes(b"\x89PNG\r\n\x1a\npreview")
        (folder / "result.json").write_text(json.dumps({n: hashlib.sha256((folder / n).read_bytes()).hexdigest() for n in ("model.glb", "preview.png")}))
        self.tick()
        self.assertEqual(self.conn.execute('SELECT status,progress,"imagePaths","glbPath" FROM scan_job').fetchone(), ("Completed", 100, [], "job/model.glb"))
        self.assertFalse((folder / "0.jpg").exists())
        self.assertTrue((folder / "model.glb").exists())


@unittest.skipUnless(os.environ.get("TEST_RUNPOD_DB_URL"), "requires disposable PostgreSQL")
class ClockTests(unittest.TestCase):
    def test_times_are_written_in_utc_whatever_zone_the_session_starts_in(self):
        # libpq starts the session in this zone, as a non-UTC server would.
        with patch.dict(os.environ, {"PGTZ": "America/Chicago"}):
            with psycopg.connect(os.environ["TEST_RUNPOD_DB_URL"]) as plain:
                self.assertEqual(plain.execute("SHOW TimeZone").fetchone()[0], "America/Chicago")
            with scan_jobs.connect(os.environ["TEST_RUNPOD_DB_URL"]) as conn:
                # What the worker writes into a column without a time zone.
                drift = conn.execute(
                    "SELECT abs(extract(epoch from now()::timestamp - (now() AT TIME ZONE 'UTC')))"
                ).fetchone()[0]
        self.assertEqual(drift, 0)


if __name__ == "__main__": unittest.main()
