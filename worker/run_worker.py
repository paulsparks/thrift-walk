"""Queue worker for 3D scans.

The web app (web/src/app/api/scan/route.ts) creates a ScanJob row, saves the
photos under SCAN_STORAGE_DIR and pushes {"jobId": ...} onto a Redis list.
This process pops job ids, runs pipeline.run_pipeline and records progress,
the finished model's path, or an error on the ScanJob row.

Once a scan finishes (or fails) its uploaded photos are deleted; only the
finished model is kept. Failed scans and abandoned uploads are cleaned up
automatically (see expire_stale).

Run it with `worker-s` (from the repo root) so secretspec injects
DATABASE_URL, REDIS_URL and SCAN_STORAGE_DIR.

It is written for a single worker process.
"""

from __future__ import annotations

import json
import logging
import multiprocessing
import os
import shutil
import signal
import sys
import time
from pathlib import Path

import psycopg
import redis

import scan_jobs
from diagnostics import ScanError
from pipeline import run_pipeline
from preview import generate_preview
from scan_jobs import JOB_ID, complete, remove_job_folders

# Must match SCAN_QUEUE in web/src/lib/scan-config.ts
QUEUE = "scan:jobs"
POP_TIMEOUT_SECONDS = 5
EXECUTION_TIMEOUT_SECONDS = 300
# Shown for any failure that is not a ScanError; the log has the details.
GENERAL_FAILURE = (
    "Something went wrong while building the model. Please try a new scan."
)

# Failed scans are removed after this many days (0 keeps them until the user
# deletes them). Finished models are never expired automatically.
FAILED_RETENTION_DAYS = int(os.environ.get("SCAN_FAILED_RETENTION_DAYS", "7"))
# A job that never got its photos (the web server died mid-upload) is abandoned
# after this long. Left alone it would count against the user's active limit.
ABANDONED_UPLOAD_HOURS = 1
CLEANUP_INTERVAL_SECONDS = 3600
# Held for as long as the worker is connected, so a second worker (or the
# Runpod dispatcher, which takes the same lock) waits instead of re-queueing
# and running the scans this one is working on. Same as runpod_dispatcher.LOCK_ID.
LOCK_ID = 684391572
LOCK_RETRY_SECONDS = 30

log = logging.getLogger("worker")


def require_env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        sys.exit(
            f"{name} is not set. Start the worker with `worker-s` so "
            "secretspec injects it."
        )
    return value


# --- ScanJob table access ---------------------------------------------------
# Columns keep their camelCase names, so they need quoting. Writes bypass
# ZenStack here (plain SQL), which is why ScanJob has no client write policies.
# complete() and the shared helpers live in scan_jobs.


def claim(conn: psycopg.Connection, job_id: str) -> list[str] | None:
    """Atomically move Pending -> Processing. None if it isn't ours to run.

    A job whose imagePaths is still NULL is mid-upload: the web app queues it
    again once its photos are saved.
    """
    row = conn.execute(
        """
        UPDATE scan_job
        SET status = 'Processing', progress = 1, error = NULL, "updatedAt" = now()
        WHERE id = %s AND status = 'Pending' AND "imagePaths" IS NOT NULL
        RETURNING "imagePaths"
        """,
        (job_id,),
    ).fetchone()
    return list(row[0]) if row else None


def set_progress(conn: psycopg.Connection, job_id: str, percent: int) -> None:
    conn.execute(
        """UPDATE scan_job SET progress = %s, "updatedAt" = now() WHERE id = %s AND status = 'Processing' """,
        (percent, job_id),
    )


def fail(conn: psycopg.Connection, job_id: str, message: str) -> None:
    scan_jobs.fail(conn, job_id, message[:500])


def discard_photos(
    conn: psycopg.Connection,
    storage_root: Path,
    job_id: str,
    image_paths: list[str],
) -> None:
    """Delete the uploaded originals once a scan is done; only the model stays.

    Never raises for file problems: a leftover photo must not turn a finished
    scan into a failed one.
    """
    try:
        scan_jobs.delete_photos(storage_root, image_paths)
        conn.execute(
            """UPDATE scan_job SET "imagePaths" = '{}' WHERE id = %s""", (job_id,)
        )
    except OSError:
        log.warning("Could not delete the photos for %s", job_id, exc_info=True)


def expire_stale(conn: psycopg.Connection, storage_root: Path) -> None:
    """Remove abandoned uploads and (optionally) old failed scans."""
    abandoned = conn.execute(
        """
        DELETE FROM scan_job
        WHERE status = 'Pending'
          AND coalesce(cardinality("imagePaths"), 0) = 0
          AND "createdAt" < now() - make_interval(hours => %s)
        RETURNING id
        """,
        (ABANDONED_UPLOAD_HOURS,),
    ).fetchall()
    remove_job_folders(storage_root, [row[0] for row in abandoned])

    failed: list[tuple[str]] = []
    if FAILED_RETENTION_DAYS > 0:
        failed = conn.execute(
            """
            DELETE FROM scan_job
            WHERE status = 'Failed'
              AND "updatedAt" < now() - make_interval(days => %s)
            RETURNING id
            """,
            (FAILED_RETENTION_DAYS,),
        ).fetchall()
        remove_job_folders(storage_root, [row[0] for row in failed])

    if abandoned or failed:
        log.info(
            "Cleaned up %d abandoned upload(s) and %d old failed scan(s)",
            len(abandoned),
            len(failed),
        )


def recover(conn: psycopg.Connection, queue: redis.Redis) -> None:
    """On startup, re-queue work that a crash or a Redis wipe left behind.

    Harmless if a job is already queued: claim() only lets one pop run it.
    Jobs without photos yet are mid-upload, so they are left alone.
    """
    conn.execute(
        """
        UPDATE scan_job
        SET status = 'Pending', progress = 0, "updatedAt" = now()
        WHERE status = 'Processing'
        """
    )
    rows = conn.execute(
        """
        SELECT id FROM scan_job
        WHERE status = 'Pending' AND cardinality("imagePaths") > 0
        ORDER BY "createdAt"
        """
    ).fetchall()
    # LPUSH oldest-first so the oldest ends up at the BRPOP end of the list.
    for (job_id,) in rows:
        queue.lpush(QUEUE, json.dumps({"jobId": job_id}))
    if rows:
        log.info("Re-queued %d unfinished scan(s)", len(rows))


# --- Running one job --------------------------------------------------------


class ScanCancelled(Exception):
    pass


def reconstruct(photos, model, channel):
    """Separate process so cancellation also stops a stalled native/GPU call."""
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s"
    )
    os.setsid()
    try:
        run_pipeline(photos, model, report=lambda p: channel.send(("progress", p)))
        generate_preview(model)
        channel.send(("done", None))
    except ScanError as exc:
        channel.send(("scan_error", str(exc)))
    except Exception as exc:
        # The traceback does not reach the parent process, so log it here.
        log.exception("Reconstruction failed")
        channel.send(("error", f"{type(exc).__name__}: {exc}"))
    finally:
        channel.close()


def run_supervised(conn, job_id, photos, model):
    context = multiprocessing.get_context("spawn")
    receiver, sender = context.Pipe(duplex=False)
    child = context.Process(target=reconstruct, args=(photos, model, sender))
    child.start()
    sender.close()
    started = time.monotonic()
    try:
        while True:
            row = conn.execute(
                "SELECT status FROM scan_job WHERE id=%s", (job_id,)
            ).fetchone()
            if not row or row[0] != "Processing":
                raise ScanCancelled()
            if time.monotonic() - started > EXECUTION_TIMEOUT_SECONDS:
                raise ScanError(
                    "The scan took longer than 5 minutes and was stopped. "
                    "Please try a new scan with fewer photos."
                )
            if receiver.poll(1):
                try:
                    kind, value = receiver.recv()
                except EOFError:
                    raise RuntimeError("Scan process exited without a result") from None
                if kind == "done":
                    return
                if kind == "scan_error":
                    raise ScanError(value)
                if kind == "error":
                    raise RuntimeError(value)
                set_progress(conn, job_id, value)
            elif not child.is_alive():
                raise RuntimeError(f"Scan process exited ({child.exitcode})")
    finally:
        # Kill the process group too: Blender can otherwise outlive its parent.
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            if child.is_alive():
                child.kill()  # canceled before the child called setsid()
        child.join()
        receiver.close()


def remove_scratch(job_dir: Path) -> None:
    """Delete run_pipeline's scratch folders (work-*).

    A scan killed for running over time (or a worker that died mid-scan)
    never reaches run_pipeline's own cleanup. The child is gone by now.
    """
    for folder in job_dir.glob("work*"):
        if folder.is_dir():
            shutil.rmtree(folder, ignore_errors=True)


def process(conn: psycopg.Connection, storage_root: Path, job_id: str) -> None:
    image_paths = claim(conn, job_id)
    if image_paths is None:
        log.info("Skipping %s (not pending)", job_id)
        return
    if not image_paths:
        fail(conn, job_id, "No photos were attached to this scan.")
        return

    log.info("Processing %s (%d photos)", job_id, len(image_paths))
    started = time.monotonic()
    try:
        photos = [(storage_root / rel).resolve() for rel in image_paths]
        if not all(p.is_relative_to(storage_root) for p in photos):
            raise ValueError("A photo path points outside the storage folder")

        try:
            run_supervised(conn, job_id, photos, storage_root / job_id / "model.glb")
        finally:
            remove_scratch(storage_root / job_id)
        if not complete(conn, job_id, f"{job_id}/model.glb"):
            raise ScanCancelled()
        discard_photos(conn, storage_root, job_id, image_paths)
        log.info("Finished %s in %.0fs", job_id, time.monotonic() - started)
    except ScanCancelled:
        scan_jobs.remove_job_folder(storage_root, job_id)
        log.info("Stopped canceled or deleted scan %s", job_id)
    except psycopg.OperationalError:
        raise  # database went away: let the outer loop reconnect and recover
    except Exception as exc:  # noqa: BLE001 - any failure should fail the job, not the worker
        log.exception("Scan %s failed", job_id)
        fail(conn, job_id, str(exc) if isinstance(exc, ScanError) else GENERAL_FAILURE)
        discard_photos(conn, storage_root, job_id, image_paths)


def parse_job_id(payload: str) -> str | None:
    try:
        job_id = json.loads(payload)["jobId"]
    except (ValueError, KeyError, TypeError):
        return None
    return job_id if isinstance(job_id, str) and JOB_ID.fullmatch(job_id) else None


def main() -> None:
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s"
    )
    storage_root = scan_jobs.storage_root(require_env("SCAN_STORAGE_DIR"))
    database_url = require_env("DATABASE_URL")
    queue = redis.Redis.from_url(
        require_env("REDIS_URL"),
        decode_responses=True,
        # BRPOP needs time to return an empty result before the socket expires.
        socket_timeout=POP_TIMEOUT_SECONDS + 5,
        socket_connect_timeout=5,
    )

    log.info("Worker started; storage at %s", storage_root)
    try:
        while True:
            try:
                with scan_jobs.connect(database_url) as conn:
                    if not conn.execute(
                        "SELECT pg_try_advisory_lock(%s)", (LOCK_ID,)
                    ).fetchone()[0]:
                        log.warning(
                            "Another scan worker or the Runpod dispatcher is "
                            "running; waiting for it to stop"
                        )
                        time.sleep(LOCK_RETRY_SECONDS)
                        continue
                    recover(conn, queue)
                    log.info("Waiting for scans on %s...", QUEUE)
                    last_cleanup = float("-inf")
                    while True:
                        if time.monotonic() - last_cleanup > CLEANUP_INTERVAL_SECONDS:
                            expire_stale(conn, storage_root)
                            last_cleanup = time.monotonic()
                        item = queue.brpop([QUEUE], timeout=POP_TIMEOUT_SECONDS)
                        if item is None:
                            continue
                        job_id = parse_job_id(item[1])
                        if job_id is None:
                            log.warning("Ignoring malformed queue item: %r", item[1])
                            continue
                        process(conn, storage_root, job_id)
            except (
                psycopg.OperationalError,
                redis.ConnectionError,
                redis.TimeoutError,
            ) as exc:
                log.warning("Lost a connection (%s); retrying in 3s", exc)
                time.sleep(3)
    except KeyboardInterrupt:
        log.info("Stopping")


if __name__ == "__main__":
    main()
