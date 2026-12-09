"""Queue-loop regressions; no database, Redis server or GPU required."""

import unittest
from unittest.mock import MagicMock, patch

import redis

import run_worker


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

    def test_socket_timeout_reconnects_and_recovers_pending_jobs(self):
        _, recover, process, sleep = self.run_loop(
            [redis.TimeoutError("Timeout reading from socket"), KeyboardInterrupt]
        )
        self.assertEqual(recover.call_count, 2)
        sleep.assert_called_once_with(3)
        process.assert_not_called()


class SupervisionTests(unittest.TestCase):
    def test_preview_precedes_done_notification(self):
        events = []
        channel = MagicMock()
        channel.send.side_effect = lambda message: events.append(message[0])
        with (
            patch.object(run_worker.os, "setsid"),
            patch.object(run_worker, "run_pipeline", side_effect=lambda *a, **kw: events.append("model")),
            patch.object(run_worker, "generate_preview", side_effect=lambda *a: events.append("preview")),
        ):
            run_worker.reconstruct([], "model.glb", channel)
        self.assertEqual(events, ["model", "preview", "done"])

    def test_preview_failure_does_not_report_done(self):
        channel = MagicMock()
        with (
            patch.object(run_worker.os, "setsid"),
            patch.object(run_worker, "run_pipeline"),
            patch.object(run_worker, "generate_preview", side_effect=RuntimeError("Render failed")),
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
                with patch.object(run_worker.multiprocessing, "get_context", return_value=context), patch.object(run_worker.os, "killpg") as kill:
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
            patch.object(run_worker.multiprocessing, "get_context", return_value=context),
            patch.object(run_worker.time, "monotonic", side_effect=[0, 301]),
            patch.object(run_worker.os, "killpg") as kill,
        ):
            with self.assertRaises(TimeoutError):
                run_worker.run_supervised(conn, "job", [], "model.glb")
        kill.assert_called_once()


if __name__ == "__main__":
    unittest.main()
