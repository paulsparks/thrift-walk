"""Transfer boundaries, isolated artifacts, and restart-safe dispatch behavior."""
import ast
import hashlib
import json
import os
import sys
import subprocess
import tempfile
import traceback
import types
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

import requests

os.environ.setdefault("PUBLIC_ORIGIN", "https://app.example.com")

import runpod_dispatcher as dispatch
import runpod_handler as worker
import scan_jobs


class Transfers(unittest.TestCase):
    def test_accepts_dispatcher_supplied_hosts(self):
        for host in ("app.example.com", "another-app.example.com"):
            url = f"https://{host}/api/scan-transfer/a/model.glb?token=signed"
            self.assertEqual(worker.checked_url(url), url)

    def test_handler_import_needs_no_origin_environment(self):
        env = {k: v for k, v in os.environ.items() if k not in ("PUBLIC_ORIGIN", "SCAN_APP_ORIGIN")}
        subprocess.run(
            [sys.executable, "-c", "import runpod_handler"],
            cwd=Path(__file__).parent, env=env, check=True, capture_output=True,
        )

    def test_rejects_invalid_transfer_urls(self):
        for url in ("http://app.example.com/api/scan-transfer/a/b",
                    "https://app.example.com/other-route/a/b",
                    "https://user:password@app.example.com/api/scan-transfer/a/b",
                    "https://app.example.com/api/scan-transfer/a/b#fragment",
                    "https:///api/scan-transfer/a/b", "file:///etc/passwd", None):
            with self.assertRaises(ValueError):
                worker.checked_url(url)

    def test_transfer_errors_do_not_quote_the_signed_url(self):
        url = "https://app.example.com/api/scan-transfer/a/b.jpg?expires=1&token=secret-token"
        failure = requests.ConnectionError(f"Max retries exceeded with url: {url}")
        with patch.object(worker.requests, "request", side_effect=failure):
            with self.assertRaises(RuntimeError) as raised:
                worker.transfer("GET", url)
        self.assertNotIn("secret-token", str(raised.exception))
        # Nor does the traceback, which would print the original as context.
        self.assertTrue(raised.exception.__suppress_context__)

    def test_valid_signature_vector(self):
        url = dispatch.signed_url("s" * 32, "GET", "scan-1", "01.jpg", 2000000000)
        self.assertIn("token=", url)
        with self.assertRaises(ValueError):
            dispatch.signed_url("s" * 32, "GET", "../scan", "01.jpg", 2000000000)

    def test_corrupt_or_partial_receipt_never_publishes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "model.glb").write_bytes(b"glTFmodel")
            (root / "preview.png").write_bytes(b"\x89PNG\r\n\x1a\npreview")
            manifest = {n: hashlib.sha256((root / n).read_bytes()).hexdigest() for n in ("model.glb", "preview.png")}
            self.assertFalse(dispatch.receipt_valid(root))
            (root / "result.json").write_text(json.dumps(manifest))
            self.assertTrue(dispatch.receipt_valid(root))
            (root / "model.glb").write_bytes(b"corrupt")
            self.assertFalse(dispatch.receipt_valid(root))

    def test_handler_limit_and_upload_order(self):
        sdk = types.SimpleNamespace(serverless=MagicMock())
        def reconstruct(photos, out, **kw):
            self.assertEqual([p.suffix for p in photos], [".jpg"] * 20)
            self.assertEqual(len(set(photos)), 20)
            out.write_bytes(b"glTFmodel")
        pipeline = types.SimpleNamespace(run_pipeline=reconstruct)
        preview = types.SimpleNamespace(generate_preview=lambda p: p.with_name("preview.png").write_bytes(b"\x89PNG\r\n\x1a\npreview"))
        urls = {n: f"https://job-destination.example.com/api/scan-transfer/scan/{n}" for n in ("model.glb", "preview.png", "result.json")}
        response = MagicMock()
        response.__enter__.return_value = response
        response.iter_content.return_value = [b"photo"]
        with patch.dict(sys.modules, {"runpod": sdk, "pipeline": pipeline, "preview": preview}), patch.object(worker, "transfer", return_value=response) as transfer:
            with self.assertRaises(ValueError):
                worker.handler({"input": {"photos": ["x"] * 21}})
            result = worker.handler({"input": {"photos": [f"https://job-destination.example.com/api/scan-transfer/scan/01.jpg"] * 20, "outputs": urls}})
            self.assertTrue(result["uploaded"])
            puts = [c.args[1] for c in transfer.call_args_list if c.args[0] == "PUT"]
            self.assertEqual(puts, list(urls.values()))

    def test_oversize_download_stops_before_pipeline(self):
        pipeline = types.SimpleNamespace(run_pipeline=MagicMock())
        response = MagicMock()
        response.__enter__.return_value = response
        response.iter_content.return_value = [b"x" * 11]
        urls = {n: f"https://job-destination.example.com/api/scan-transfer/scan/{n}" for n in ("model.glb", "preview.png", "result.json")}
        with patch.dict(sys.modules, {"runpod": MagicMock(), "pipeline": pipeline, "preview": MagicMock()}), patch.object(worker, "transfer", return_value=response), patch.object(worker, "MAX_PHOTO_BYTES", 10):
            with self.assertRaises(ValueError):
                worker.handler({"input": {"photos": [f"https://job-destination.example.com/api/scan-transfer/scan/01.jpg"] * 3, "outputs": urls}})
            pipeline.run_pipeline.assert_not_called()


class Retries(unittest.TestCase):
    URL = "https://app.example.com/api/scan-transfer/a/01.jpg?token=secret-token"

    def setUp(self):
        self.now = 0.0
        clock = types.SimpleNamespace(monotonic=lambda: self.now, sleep=self.sleep)
        for target, name, value in ((worker, "time", clock), (worker.log, "warning", MagicMock())):
            patcher = patch.object(target, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def sleep(self, seconds):
        self.now += seconds

    def answer(self, status=200, chunks=()):
        response = MagicMock(status_code=status)
        response.__enter__.return_value = response
        response.iter_content.return_value = chunks
        return response

    def upload(self, *answers, deadline=300):
        with patch.object(worker.requests, "request", side_effect=answers) as request:
            try:
                worker.upload(self.URL, b"model", deadline)
            finally:
                self.bodies = [c.kwargs["data"] for c in request.call_args_list]

    def test_temporary_failures_send_the_whole_body_again(self):
        self.upload(
            requests.ConnectionError(), requests.ReadTimeout(),
            self.answer(502), self.answer(429), self.answer(204),
        )
        self.assertEqual(self.bodies, [b"model"] * 5)

    def test_refusals_are_not_repeated(self):
        for refusal in (self.answer(403), self.answer(413), self.answer(302), requests.exceptions.InvalidHeader()):
            with self.subTest(refusal=refusal), self.assertRaises(RuntimeError):
                self.upload(refusal, self.answer(204))
            self.assertEqual(len(self.bodies), 1)

    def test_it_gives_up_in_the_end(self):
        with self.assertRaisesRegex(RuntimeError, "HTTP 503"):
            self.upload(*[self.answer(503)] * 9)
        self.assertEqual(len(self.bodies), len(worker.RETRY_DELAYS) + 1)

    def test_no_new_try_once_the_job_is_out_of_time(self):
        with self.assertRaises(RuntimeError):
            self.upload(*[requests.ConnectionError()] * 9, deadline=10)
        self.assertEqual(len(self.bodies), 3)
        self.assertLess(self.now, 10)

    def test_a_download_cut_off_halfway_starts_over(self):
        def cut_off():
            yield b"half"
            raise requests.exceptions.ChunkedEncodingError(self.URL)

        answers = [self.answer(chunks=cut_off()), self.answer(chunks=[b"whole", b" photo"])]
        with tempfile.TemporaryDirectory() as tmp, patch.object(worker.requests, "request", side_effect=answers):
            path = Path(tmp) / "photo.jpg"
            worker.download(self.URL, path, 300)
            self.assertEqual(path.read_bytes(), b"whole photo")
        self.assertNotIn("secret-token", str(worker.log.warning.call_args_list))


class DispatchRecovery(unittest.TestCase):
    def test_prisma_schema_option_is_removed_without_losing_libpq_options(self):
        self.assertEqual(
            scan_jobs.postgres_url("postgresql://user:pass@localhost/db?schema=public&sslmode=require"),
            "postgresql://user:pass@localhost/db?sslmode=require",
        )

    def test_unconfirmed_submission_is_not_resubmitted_after_restart(self):
        conn = MagicMock()
        conn.execute.return_value.fetchall.side_effect = [ [("scan-1", [], None, 2000000000, 1900000000, 1)], [], [] ]
        conn.execute.return_value.fetchone.side_effect = [(1,), None]
        session = MagicMock()
        with tempfile.TemporaryDirectory() as tmp, patch.object(dispatch.time, "time", return_value=1900000000):
            dispatch.tick(conn, Path(tmp), "endpoint", "s" * 32, session)
        session.post.assert_not_called()
        session.get.assert_not_called()

    def test_submission_limits_processing_to_five_minutes(self):
        conn = MagicMock()
        conn.execute.return_value.fetchall.side_effect = [[], [], []]
        conn.execute.return_value.fetchone.side_effect = [
            (0,), ("scan-1", [f"scan-1/{i}.jpg" for i in range(20)]), None,
        ]
        session = MagicMock()
        session.post.return_value.status_code = 200
        session.post.return_value.json.return_value = {"id": "remote-1"}
        dispatch.tick(conn, Path("/tmp"), "endpoint", "s" * 32, session)
        self.assertEqual(session.post.call_args.kwargs["json"]["policy"]["executionTimeout"], 300000)
        self.assertEqual(worker.JOB_SECONDS, 300)
        self.assertEqual(len(session.post.call_args.kwargs["json"]["input"]["photos"]), 20)

    def test_three_outstanding_scans_prevent_more_submissions(self):
        conn = MagicMock()
        conn.execute.return_value.fetchall.side_effect = [[], [], []]
        conn.execute.return_value.fetchone.return_value = (3,)
        session = MagicMock()
        dispatch.tick(conn, Path("/tmp"), "endpoint", "s" * 32, session)
        session.post.assert_not_called()

    def test_canceled_scan_without_a_remote_id_still_loses_its_folder(self):
        conn = MagicMock()
        conn.execute.return_value.fetchall.return_value = [("scan-1", None, "Cancelled")]
        session = MagicMock()
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "scan-1"
            folder.mkdir()
            (folder / "0.jpg").write_bytes(b"original")
            dispatch.cancel_inactive(conn, "https://api.example.com", session, Path(tmp))
            self.assertFalse(folder.exists())
        # Nothing to stop remotely, and the journal must not select it again.
        session.post.assert_not_called()
        self.assertIn("cancelled_at IS NULL", conn.execute.call_args_list[0].args[0])
        self.assertIn("SET cancelled_at", conn.execute.call_args_list[1].args[0])

    def test_a_folder_waits_for_its_remote_job_to_be_canceled(self):
        conn = MagicMock()
        conn.execute.return_value.fetchall.return_value = [("scan-1", "remote-1", "Cancelled")]
        session = MagicMock()
        session.post.side_effect = requests.Timeout()
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "scan-1"
            folder.mkdir()
            dispatch.cancel_inactive(conn, "https://api.example.com", session, Path(tmp))
            self.assertTrue(folder.exists())


class FailureMessages(unittest.TestCase):
    """A failed cloud scan tells the player why, and nothing internal."""

    GENERIC = "Cloud reconstruction ended with FAILED. Please try a new scan."

    def run_handler(self, run_pipeline, photo=b"photo"):
        """What Runpod's status route answers when `run_pipeline` raises.

        Follows run_job in runpod 1.10.1 (serverless/modules/rp_job.py).
        """
        response = MagicMock()
        response.__enter__.return_value = response
        response.iter_content.return_value = [photo]
        base = "https://app.example.com/api/scan-transfer/scan"
        job = {"input": {
            "photos": [f"{base}/01.jpg"] * 3,
            "outputs": {n: f"{base}/{n}" for n in ("model.glb", "preview.png", "result.json")},
        }}
        modules = {
            "runpod": MagicMock(),
            "pipeline": types.SimpleNamespace(run_pipeline=run_pipeline),
            "preview": MagicMock(),
        }
        with patch.dict(sys.modules, modules), patch.object(worker, "transfer", return_value=response):
            try:
                error = worker.handler(job)["error"]
            except Exception as exc:
                error = json.dumps({
                    "error_type": str(type(exc)),
                    "error_message": str(exc),
                    "error_traceback": traceback.format_exc(),
                })
        return {"id": "remote-1", "status": "FAILED", "error": error}

    def stored_message(self, status):
        """What the dispatcher saves on the scan, which the site shows."""
        conn, session = MagicMock(), MagicMock()
        conn.execute.return_value.fetchall.return_value = [
            ("scan-1", [], "remote-1", 2000000000, 1900000000, 50)
        ]
        session.get.return_value.status_code = 200
        session.get.return_value.json.return_value = status
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(dispatch.time, "time", return_value=1900000000),
            patch.object(dispatch, "fail") as fail,
            patch.object(dispatch.log, "warning") as warning,
        ):
            dispatch._poll_processing(conn, Path(tmp), "https://api.example.com", session)
        self.logged = str(warning.call_args_list)
        fail.assert_called_once()
        return fail.call_args.args[2]

    def test_an_unreadable_photo_is_named_to_the_player(self):
        import pipeline  # the real one, before run_handler replaces it

        def run_pipeline(photos, model, report):
            pipeline.prepare_images(photos, model.parent / "images")

        status = self.run_handler(run_pipeline, photo=b"not a photo")
        self.assertEqual(
            self.stored_message(status),
            "Photo 1 could not be read. Please retake it and try again.",
        )

    def test_an_internal_error_stays_in_the_logs(self):
        for failure in (
            RuntimeError("blender /app/secret.py failed"),
            ValueError("https://app.example.com/api/scan-transfer/a?token=secret"),
            OSError("/tmp/scan-secret/model.glb"),
        ):
            with self.subTest(failure=failure):
                status = self.run_handler(MagicMock(side_effect=failure))
                self.assertEqual(self.stored_message(status), self.GENERIC)
                self.assertIn("secret", self.logged)

    def test_errors_without_a_reason_give_the_general_message(self):
        # An older image, Runpod itself, or a damaged answer.
        for error in (
            None, "", "job timed out", "null", "3", "[]", '"text"', "{", {"a": 1}, 7,
            json.dumps({"error_message": "Photo 3 could not be read."}),
            *(json.dumps({"user_message": value}) for value in (None, "", " ", 7, ["x"], {"a": "x"})),
        ):
            with self.subTest(error=error):
                self.assertEqual(
                    self.stored_message({"status": "FAILED", "error": error}), self.GENERIC
                )
        self.assertEqual(self.stored_message({"status": "FAILED"}), self.GENERIC)
        self.assertEqual(
            self.stored_message({"status": "TIMED_OUT"}),
            "Cloud reconstruction ended with TIMED_OUT. Please try a new scan.",
        )

    def test_a_long_reason_is_cut(self):
        error = json.dumps({"user_message": "x" * 900})
        self.assertEqual(
            self.stored_message({"status": "FAILED", "error": error}), "x" * 500
        )

    def test_the_pipeline_marks_its_reasons_for_the_player(self):
        import numpy as np

        import pipeline
        from diagnostics import ScanError

        same_side = np.stack([np.eye(4)] * 3)
        empty = [np.zeros((4, 3))]
        for expected, call in (
            ("same side", lambda: pipeline.check_camera_spread(same_side)),
            ("Too few 3D points", lambda: pipeline.fuse_views(empty, [np.zeros(4)], empty, [np.eye(4)])),
            ("3 to 20 photos", lambda: pipeline.run_pipeline([], Path("model.glb"))),
        ):
            with self.subTest(expected), self.assertRaisesRegex(ScanError, expected):
                call()


class Connection(unittest.TestCase):
    def test_the_session_clock_is_set_to_utc(self):
        with patch.object(scan_jobs.psycopg, "connect") as connect:
            conn = scan_jobs.connect("postgresql://localhost/db?schema=public")
        connect.assert_called_once_with("postgresql://localhost/db", autocommit=True)
        conn.execute.assert_called_once_with("SET TIME ZONE 'UTC'")

    def test_a_connection_that_cannot_be_set_up_is_closed(self):
        with patch.object(scan_jobs.psycopg, "connect") as connect:
            connect.return_value.execute.side_effect = RuntimeError("refused")
            with self.assertRaises(RuntimeError):
                scan_jobs.connect("postgresql://localhost/db")
        connect.return_value.close.assert_called_once_with()


class Image(unittest.TestCase):
    def test_every_module_the_image_runs_is_copied_into_it(self):
        """A module the pipeline imports but the image lacks only fails at scan time."""
        worker_dir = Path(__file__).parent
        copied = set()
        for line in (worker_dir / "Dockerfile.runpod").read_text().splitlines():
            if line.startswith("COPY "):
                copied.update(
                    Path(word).name for word in line.split()[1:-1] if word.endswith(".py")
                )
        allowed = {
            Path(line[1:]).name
            for line in (worker_dir / "Dockerfile.runpod.dockerignore").read_text().splitlines()
            if line.startswith("!") and line.endswith(".py")
        }
        self.assertIn("pipeline.py", copied)
        self.assertEqual(copied - allowed, set(), "copied but excluded by the dockerignore")
        for name in sorted(copied):
            for node in ast.walk(ast.parse((worker_dir / name).read_text())):
                if isinstance(node, ast.Import):
                    modules = [alias.name for alias in node.names]
                elif isinstance(node, ast.ImportFrom) and not node.level:
                    modules = [node.module]
                else:
                    continue
                for module in modules:
                    local = module.split(".")[0] + ".py"
                    if (worker_dir / local).exists():
                        self.assertIn(local, copied, f"{name} imports {local}")
        # Run as a script by outline.py, so no import names it.
        self.assertIn("outline_model.py", copied)


if __name__ == "__main__":
    unittest.main()
