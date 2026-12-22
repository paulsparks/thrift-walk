"""Queue-loop regressions; no Redis server or GPU required.

DatabaseTests run only when TEST_WORKER_DB_URL (or TEST_RUNPOD_DB_URL) points
at a disposable PostgreSQL database.
"""

import os
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import MagicMock, patch

import psycopg
import redis
from psycopg import sql

import run_worker
import scan_jobs
from diagnostics import ScanError


class QueueLoopTests(unittest.TestCase):
    def run_loop(self, replies):
        queue = MagicMock()
        queue.brpop.side_effect = replies
        env = {
            "SCAN_STORAGE_DIR": "/tmp/thriftwalk-worker-test",
            "DATABASE_URL": "postgresql://localhost/test",
            "REDIS_URL": "redis://localhost:6379",
        }
        with (
            patch.dict(run_worker.os.environ, env),
            patch.object(
                run_worker.redis.Redis, "from_url", return_value=queue
            ) as factory,
            patch.object(run_worker.psycopg, "connect"),
            patch.object(run_worker, "recover") as recover,
            patch.object(run_worker, "expire_stale"),
            patch.object(run_worker, "process") as process,
            patch.object(run_worker.time, "sleep") as sleep,
        ):
            run_worker.main()
        return factory, recover, process, sleep

    def test_empty_queue_keeps_polling_then_processes_job(self):
        factory, recover, process, sleep = self.run_loop(
            [None, None, (run_worker.QUEUE, '{"jobId":"scan-1"}'), KeyboardInterrupt]
        )
        self.assertGreater(
            factory.call_args.kwargs["socket_timeout"], run_worker.POP_TIMEOUT_SECONDS
        )
        recover.assert_called_once()
        process.assert_called_once()
        self.assertEqual(process.call_args.args[2], "scan-1")
        sleep.assert_not_called()

    def test_waits_while_another_worker_holds_the_lock(self):
        queue = MagicMock()
        queue.brpop.side_effect = [KeyboardInterrupt]
        env = {
            "SCAN_STORAGE_DIR": "/tmp/thriftwalk-worker-test",
            "DATABASE_URL": "postgresql://localhost/test",
            "REDIS_URL": "redis://localhost:6379",
        }
        held, free = MagicMock(), MagicMock()
        held.execute.return_value.fetchone.return_value = (False,)
        free.execute.return_value.fetchone.return_value = (True,)
        connections = iter([held, free])
        with (
            patch.dict(run_worker.os.environ, env),
            patch.object(run_worker.redis.Redis, "from_url", return_value=queue),
            patch.object(
                run_worker.scan_jobs,
                "connect",
                side_effect=lambda _url: MagicMock(
                    __enter__=MagicMock(return_value=next(connections))
                ),
            ),
            patch.object(run_worker, "recover") as recover,
            patch.object(run_worker, "expire_stale"),
            patch.object(run_worker.time, "sleep") as sleep,
        ):
            run_worker.main()
        # Nothing re-queued (or stolen) until the other worker has gone.
        sleep.assert_called_once_with(run_worker.LOCK_RETRY_SECONDS)
        recover.assert_called_once()
        self.assertIs(recover.call_args.args[0], free)

    def test_socket_timeout_reconnects_and_recovers_pending_jobs(self):
        _, recover, process, sleep = self.run_loop(
            [redis.TimeoutError("Timeout reading from socket"), KeyboardInterrupt]
        )
        self.assertEqual(recover.call_count, 2)
        sleep.assert_called_once_with(3)
        process.assert_not_called()


class StorageRootTests(unittest.TestCase):
    def test_relative_setting_starts_at_the_repository_root(self):
        # Not at the folder the worker was started from: the web app has to
        # find the same folder, and it is started from somewhere else.
        repository = Path(run_worker.__file__).resolve().parent.parent
        with tempfile.TemporaryDirectory() as elsewhere:
            previous = os.getcwd()
            os.chdir(elsewhere)
            try:
                found = scan_jobs.storage_root("storage/scans")
            finally:
                os.chdir(previous)
        self.assertEqual(found, repository / "storage" / "scans")

    def test_absolute_setting_is_used_as_it_is(self):
        self.assertEqual(scan_jobs.storage_root("/data/scans"), Path("/data/scans"))

    def test_worker_uses_it(self):
        queue = MagicMock()
        queue.brpop.side_effect = [KeyboardInterrupt]
        env = {
            "SCAN_STORAGE_DIR": "storage/scans",
            "DATABASE_URL": "postgresql://localhost/test",
            "REDIS_URL": "redis://localhost:6379",
        }
        with (
            patch.dict(run_worker.os.environ, env),
            patch.object(run_worker.redis.Redis, "from_url", return_value=queue),
            patch.object(run_worker.psycopg, "connect"),
            patch.object(run_worker, "recover"),
            patch.object(run_worker, "expire_stale") as expire_stale,
        ):
            run_worker.main()
        self.assertEqual(
            expire_stale.call_args.args[1],
            scan_jobs.storage_root("storage/scans"),
        )


class ScratchCleanupTests(unittest.TestCase):
    def test_a_killed_scan_leaves_no_scratch_behind(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            job = root / "scan-1"
            job.mkdir()
            photo = job / "01.jpg"
            photo.write_bytes(b"photo")

            def killed(*_args):
                # run_pipeline's finally never runs when the child is killed.
                (job / "work-abc" / "images").mkdir(parents=True)
                raise ScanError("The scan took longer than 5 minutes")

            conn = MagicMock()
            with (
                patch.object(run_worker, "claim", return_value=["scan-1/01.jpg"]),
                patch.object(run_worker, "run_supervised", side_effect=killed),
                patch.object(run_worker, "fail") as fail,
                self.assertLogs("worker", level="ERROR"),
            ):
                run_worker.process(conn, root, "scan-1")
            fail.assert_called_once()
            self.assertEqual(
                fail.call_args.args[2], "The scan took longer than 5 minutes"
            )
            self.assertEqual(list(job.iterdir()), [])


class FailureMessageTests(unittest.TestCase):
    def stored_message(self, run_supervised=run_worker.run_supervised):
        """What process() saves on a scan of one photo, which the site shows."""
        conn = MagicMock()
        conn.execute.return_value.fetchone.return_value = ("Processing",)
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(run_worker, "claim", return_value=["scan-1/01.jpg"]),
            patch.object(run_worker, "run_supervised", run_supervised),
            patch.object(run_worker, "fail") as fail,
            self.assertLogs("worker", level="ERROR") as logs,
        ):
            run_worker.process(conn, Path(tmp).resolve(), "scan-1")
        self.logged = "\n".join(logs.output)
        fail.assert_called_once()
        return fail.call_args.args[2]

    def test_a_reason_for_the_player_survives_the_child_process(self):
        # A real child: the pipeline refuses a single photo before any model.
        self.assertEqual(self.stored_message(), "A scan requires 3 to 20 photos")

    def test_an_internal_error_stays_in_the_log(self):
        def run_supervised(conn, job_id, photos, model):
            channel = MagicMock()
            failure = RuntimeError("Command '/srv/secret/unwrap.py' failed")
            with (
                patch.object(run_worker.os, "setsid"),
                patch.object(run_worker, "run_pipeline", side_effect=failure),
            ):
                run_worker.reconstruct(photos, model, channel)
            kind, value = channel.send.call_args.args[0]
            self.assertEqual(kind, "error")
            raise RuntimeError(value)

        message = self.stored_message(run_supervised=run_supervised)
        self.assertEqual(message, run_worker.GENERAL_FAILURE)
        self.assertIn("/srv/secret/unwrap.py", self.logged)


MIGRATIONS = scan_jobs.REPOSITORY_ROOT / "web/zenstack/migrations"
DATABASE_URL = os.environ.get("TEST_WORKER_DB_URL") or os.environ.get(
    "TEST_RUNPOD_DB_URL"
)


@unittest.skipUnless(DATABASE_URL, "requires a disposable PostgreSQL database")
class DatabaseTests(unittest.TestCase):
    """Real SQL against the web app's scan_job table, in a throwaway schema."""

    def setUp(self):
        self.conn = psycopg.connect(DATABASE_URL, autocommit=True)
        self.schema = "test_worker_" + uuid.uuid4().hex
        self.conn.execute(
            sql.SQL("CREATE SCHEMA {}").format(sql.Identifier(self.schema))
        )
        self.conn.execute(
            sql.SQL("SET search_path TO {}").format(sql.Identifier(self.schema))
        )
        table = (MIGRATIONS / "20261116223312_scan_jobs/migration.sql").read_text()
        # The owner's table is not needed here.
        self.conn.execute(table.split("-- AddForeignKey")[0])
        self.conn.execute("""ALTER TYPE "ScanStatus" ADD VALUE 'Cancelled'""")
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.conn.execute(
            sql.SQL("DROP SCHEMA {} CASCADE").format(sql.Identifier(self.schema))
        )
        self.conn.close()
        self.tmp.cleanup()

    def add(self, job_id, photos=None, hours_old=0, status="Pending"):
        # imagePaths is left out, as the web app does, when photos is None.
        columns = ["id", "name", "status", '"ownerId"', '"createdAt"']
        values = [job_id, job_id, status, "owner", f"{hours_old} hours"]
        if photos is not None:
            columns.append('"imagePaths"')
            values.append(photos)
        placeholders = ["%s", "%s", "%s", "%s", "now() - %s::interval"]
        placeholders += ["%s"] * (len(values) - len(placeholders))
        self.conn.execute(
            f"INSERT INTO scan_job ({', '.join(columns)}) "
            f"VALUES ({', '.join(placeholders)})",
            values,
        )
        (self.root / job_id).mkdir()

    def ids(self):
        rows = self.conn.execute("SELECT id FROM scan_job ORDER BY id").fetchall()
        return [row[0] for row in rows]

    def test_abandoned_upload_without_photos_is_removed(self):
        self.add("abandoned-null", hours_old=2)
        self.add("abandoned-empty", photos=[], hours_old=2)
        self.add("uploading", hours_old=0)
        self.add("waiting", photos=["waiting/01.jpg"], hours_old=2)
        self.add("failed-recently", hours_old=2, status="Failed")
        with self.assertLogs("worker", level="INFO"):
            run_worker.expire_stale(self.conn, self.root)
        self.assertEqual(self.ids(), ["failed-recently", "uploading", "waiting"])
        self.assertFalse((self.root / "abandoned-null").exists())
        self.assertFalse((self.root / "abandoned-empty").exists())
        self.assertTrue((self.root / "uploading").exists())

    def test_recover_skips_uploads_still_in_progress(self):
        self.add("uploading")
        self.add("ready", photos=["ready/01.jpg"])
        queue = MagicMock()
        with self.assertLogs("worker", level="INFO"):
            run_worker.recover(self.conn, queue)
        queue.lpush.assert_called_once_with(run_worker.QUEUE, '{"jobId": "ready"}')

    def test_claim_leaves_an_upload_in_progress_alone(self):
        # A stray queue item for a job whose photos are still being saved must
        # not take the job (or stop the worker with a TypeError).
        self.add("uploading")
        self.assertIsNone(run_worker.claim(self.conn, "uploading"))
        status = self.conn.execute("SELECT status FROM scan_job").fetchone()[0]
        self.assertEqual(status, "Pending")


class SupervisionTests(unittest.TestCase):
    def test_preview_precedes_done_notification(self):
        events = []
        channel = MagicMock()
        channel.send.side_effect = lambda message: events.append(message[0])
        with (
            patch.object(run_worker.os, "setsid"),
            patch.object(
                run_worker,
                "run_pipeline",
                side_effect=lambda *a, **kw: events.append("model"),
            ),
            patch.object(
                run_worker,
                "generate_preview",
                side_effect=lambda *a: events.append("preview"),
            ),
        ):
            run_worker.reconstruct([], "model.glb", channel)
        self.assertEqual(events, ["model", "preview", "done"])

    def test_preview_failure_does_not_report_done(self):
        channel = MagicMock()
        with (
            patch.object(run_worker.os, "setsid"),
            patch.object(run_worker, "run_pipeline"),
            patch.object(
                run_worker,
                "generate_preview",
                side_effect=RuntimeError("Render failed"),
            ),
            self.assertLogs("worker", level="ERROR"),
        ):
            run_worker.reconstruct([], "model.glb", channel)
        self.assertEqual(channel.send.call_args.args[0][0], "error")

    def test_cancel_or_delete_kills_child(self):
        for row in [None, ("Cancelled",), ("Failed",)]:
            with self.subTest(row=row):
                conn = MagicMock()
                conn.execute.return_value.fetchone.return_value = row
                context = MagicMock()
                receiver, sender = MagicMock(), MagicMock()
                context.Pipe.return_value = receiver, sender
                with (
                    patch.object(
                        run_worker.multiprocessing, "get_context", return_value=context
                    ),
                    patch.object(run_worker.os, "killpg") as kill,
                ):
                    with self.assertRaises(run_worker.ScanCancelled):
                        run_worker.run_supervised(conn, "job", [], "model.glb")
                kill.assert_called_once()
                context.Process.return_value.join.assert_called_once()

    def test_hung_child_times_out(self):
        conn = MagicMock()
        conn.execute.return_value.fetchone.return_value = ("Processing",)
        context = MagicMock()
        context.Pipe.return_value = MagicMock(), MagicMock()
        with (
            patch.object(
                run_worker.multiprocessing, "get_context", return_value=context
            ),
            patch.object(run_worker.time, "monotonic", side_effect=[0, 301]),
            patch.object(run_worker.os, "killpg") as kill,
        ):
            with self.assertRaisesRegex(ScanError, "longer than 5 minutes"):
                run_worker.run_supervised(conn, "job", [], "model.glb")
        kill.assert_called_once()


if __name__ == "__main__":
    unittest.main()
