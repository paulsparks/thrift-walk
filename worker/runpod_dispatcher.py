"""CPU-only dispatcher. Run exactly one alongside the app; never run worker-s with it.

Claims and journals are one transaction. A lost submit response is NOT retried:
its receipt may still arrive; otherwise startup times out after three minutes.
"""

import hashlib
import hmac
import json
import logging
import os
import re
import time
from pathlib import Path
from urllib.parse import quote, urlencode, urlsplit

import requests

from scan_jobs import (
    JOB_ID,
    complete,
    connect,
    delete_photos,
    fail,  # keeps photos for investigation; the user can delete the failed scan
    remove_job_folder,
    storage_root,
)

log = logging.getLogger("runpod-dispatcher")
ORIGIN = os.environ.get("PUBLIC_ORIGIN", "").rstrip("/")
_origin = urlsplit(ORIGIN)
if (
    _origin.scheme != "https"
    or not _origin.hostname
    or _origin.username is not None
    or _origin.password is not None
    or _origin.path
    or _origin.query
    or _origin.fragment
):
    raise ValueError(
        "PUBLIC_ORIGIN must be an HTTPS origin without a path, credentials, query or fragment"
    )
LOCK_ID = 684391572
TTL = 3600
START_TIMEOUT = 180
MAX_MESSAGE = 500  # characters of a failure message; same as the local worker
MAX_ACTIVE = 3  # concurrent Runpod jobs; matches the endpoint's worker limit


def signed_url(secret, method, job_id, filename, expires):
    if not JOB_ID.fullmatch(job_id) or not re.fullmatch(r"[A-Za-z0-9.-]+", filename):
        raise ValueError("Invalid transfer path")
    message = f"{method}\n{job_id}\n{filename}\n{expires}"
    token = hmac.new(secret.encode(), message.encode(), hashlib.sha256).hexdigest()
    return f"{ORIGIN}/api/scan-transfer/{job_id}/{filename}?" + urlencode(
        {"expires": expires, "token": token}
    )


def receipt_valid(folder):
    try:
        manifest = json.loads((folder / "result.json").read_text())
        files = {}
        for name in ("model.glb", "preview.png"):
            files[name] = (folder / name).read_bytes()
            if hashlib.sha256(files[name]).hexdigest() != manifest[name]:
                return False
        return (
            files["model.glb"][:4] == b"glTF"
            and files["preview.png"][:8] == b"\x89PNG\r\n\x1a\n"
        )
    except (OSError, ValueError, KeyError, TypeError):
        return False


def user_message(result):
    """The reason for the player that runpod_handler put in a failed job's error.

    None for anything else: Runpod's own errors hold tracebacks and paths, and an
    image built before the handler sent a reason only has those.
    """
    try:
        message = json.loads(result["error"])["user_message"]
    except (KeyError, TypeError, ValueError):
        return None
    if not isinstance(message, str):
        return None
    return message.strip()[:MAX_MESSAGE] or None


def finish(conn, root, job_id, photos):
    # Also resumes cleanup of an already Completed scan, so the result is unused.
    complete(conn, job_id, f"{job_id}/model.glb")
    delete_photos(root, photos)
    conn.execute(
        "UPDATE scan_job SET \"imagePaths\"='{}' WHERE id=%s AND status='Completed'",
        (job_id,),
    )


def cancel_inactive(conn, base, session, root):
    # The journal deliberately survives scan deletion. Retrying cancellation is
    # safe; never discard a remote ID just because the user's row is gone.
    # A canceled scan with no remote ID has nothing to stop remotely, but its
    # folder is still ours to remove. Submission runs on this same loop, so a
    # missing ID here will not arrive later.
    rows = conn.execute("""SELECT d.job_id, d.remote_id, j.status FROM scan_runpod_dispatch d
        LEFT JOIN scan_job j ON j.id=d.job_id
        WHERE (j.id IS NULL OR j.status IN ('Cancelled','Failed'))
        AND (d.remote_id IS NOT NULL OR j.status='Cancelled')
        AND d.cancelled_at IS NULL""").fetchall()
    for job_id, remote_id, status in rows:
        try:
            if remote_id:
                response = session.post(
                    f"{base}/cancel/{quote(remote_id, safe='')}", timeout=10
                )
                if response.status_code != 404:
                    response.raise_for_status()
            conn.execute(
                "UPDATE scan_runpod_dispatch SET cancelled_at=now() WHERE job_id=%s",
                (job_id,),
            )
            # The web app leaves a canceled in-progress scan's folder for us,
            # since the remote job was still using it. It has stopped now, and
            # transfers are refused for non-Processing jobs.
            if status == "Cancelled":
                remove_job_folder(root, job_id)
        except requests.RequestException:
            log.warning("Remote cancellation pending for scan %s", job_id)
    # Unknown submissions remain recoverable until their remote TTL has passed.
    conn.execute("""DELETE FROM scan_runpod_dispatch d WHERE
        NOT EXISTS (SELECT 1 FROM scan_job j WHERE j.id=d.job_id)
        AND d.expires_at < now() - interval '1 day'""")


def tick(conn, root, endpoint, secret, session):
    base = f"https://api.runpod.ai/v2/{endpoint}"
    _poll_processing(conn, root, base, session)
    cancel_inactive(conn, base, session, root)
    _resume_cleanup(conn, root)
    _submit_pending(conn, base, secret, session)


def _poll_processing(conn, root, base, session):
    rows = conn.execute("""SELECT j.id, j."imagePaths", d.remote_id,
        extract(epoch from d.expires_at)::bigint,
        extract(epoch from d.created_at)::bigint, j.progress FROM scan_job j
        JOIN scan_runpod_dispatch d ON d.job_id=j.id WHERE j.status='Processing' """).fetchall()
    for job_id, photos, remote_id, expires, created, previous_progress in rows:
        if receipt_valid(root / job_id):
            finish(conn, root, job_id, photos)
            continue
        if time.time() > expires + 60:
            fail(
                conn,
                job_id,
                "Cloud scan expired before a complete model was received. Please try a new scan.",
            )
            continue
        if previous_progress <= 1 and time.time() > created + START_TIMEOUT:
            fail(
                conn,
                job_id,
                "The scanner did not start within 3 minutes. Please try a new scan.",
            )
            log.warning(
                "Startup timed out for scan %s (submission confirmed=%s)",
                job_id,
                bool(remote_id),
            )
            continue
        if not remote_id:
            continue  # ambiguous submission: wait for durable receipt, never resubmit
        try:
            response = session.get(
                f"{base}/status/{quote(remote_id, safe='')}", timeout=10
            )
            if response.status_code == 404:
                continue  # result retention may have elapsed; receipt/TTL handles it
            response.raise_for_status()
            result = response.json()
        except (requests.RequestException, ValueError):
            log.warning("Status temporarily unavailable for scan %s", job_id)
            continue
        if not isinstance(result, dict):
            log.warning("Invalid status response for scan %s", job_id)
            continue
        status = result.get("status")
        if status in ("FAILED", "CANCELLED", "TIMED_OUT"):
            log.warning(
                "Remote job for scan %s ended with %s: %.4000r",
                job_id,
                status,
                result.get("error"),
            )
            fail(
                conn,
                job_id,
                user_message(result)
                or f"Cloud reconstruction ended with {status}. Please try a new scan.",
            )
        elif status == "COMPLETED":
            # Uploads may have finished between the first receipt check and poll.
            if receipt_valid(root / job_id):
                finish(conn, root, job_id, photos)
            else:
                fail(
                    conn,
                    job_id,
                    "Cloud worker finished without valid model and preview files.",
                )
        elif status == "IN_PROGRESS":
            output = result.get("output")
            progress = output.get("progress", 5) if isinstance(output, dict) else 5
            # The status alone proves startup, even if progress is malformed.
            if not isinstance(progress, int):
                progress = 5
            conn.execute(
                "UPDATE scan_job SET progress=GREATEST(progress,%s), \"updatedAt\"=now() WHERE id=%s AND status='Processing'",
                (min(95, max(5, progress)), job_id),
            )


def _resume_cleanup(conn, root):
    """Resume cleanup after a crash between publishing and deleting originals."""
    for job_id, photos in conn.execute("""SELECT j.id,j."imagePaths" FROM scan_job j
        JOIN scan_runpod_dispatch d ON d.job_id=j.id
        WHERE j.status='Completed' AND cardinality(j."imagePaths")>0""").fetchall():
        finish(conn, root, job_id, photos)


def _submit_pending(conn, base, secret, session):
    active = conn.execute(
        "SELECT count(*) FROM scan_job j JOIN scan_runpod_dispatch d ON d.job_id=j.id WHERE j.status='Processing'"
    ).fetchone()[0]
    for _ in range(max(0, MAX_ACTIVE - active)):
        # Durable journal precedes the network request. Restart never re-submits it.
        with conn.transaction():
            row = conn.execute("""SELECT id,"imagePaths" FROM scan_job WHERE status='Pending'
                AND cardinality("imagePaths")>0 ORDER BY "createdAt" LIMIT 1 FOR UPDATE SKIP LOCKED""").fetchone()
            if not row:
                break
            job_id, photos = row
            expires = int(time.time()) + TTL
            conn.execute(
                "UPDATE scan_job SET status='Processing', progress=1, \"updatedAt\"=now() WHERE id=%s",
                (job_id,),
            )
            conn.execute(
                "INSERT INTO scan_runpod_dispatch(job_id,expires_at) VALUES (%s,to_timestamp(%s))",
                (job_id, expires),
            )
        if not 3 <= len(photos) <= 20 or any(
            Path(p).parent.as_posix() != job_id for p in photos
        ):
            fail(conn, job_id, "A scan requires 3 to 20 valid photos.")
            continue
        payload = {
            "input": {
                "photos": [
                    signed_url(secret, "GET", job_id, Path(p).name, expires + 60)
                    for p in photos
                ],
                "outputs": {
                    name: signed_url(secret, "PUT", job_id, name, expires + 60)
                    for name in ("model.glb", "preview.png", "result.json")
                },
            },
            "policy": {"executionTimeout": 300000, "ttl": TTL * 1000},
        }
        try:
            response = session.post(f"{base}/run", json=payload, timeout=30)
            # A definite rejection did not enqueue work; don't strand it at 1%.
            if 400 <= response.status_code < 500 and response.status_code != 408:
                fail(
                    conn,
                    job_id,
                    f"Cloud scanner rejected the request (HTTP {response.status_code}). Please try again later.",
                )
                log.warning(
                    "Submission rejected for scan %s: HTTP %s",
                    job_id,
                    response.status_code,
                )
                continue
            response.raise_for_status()
            remote_id = response.json()["id"]
            if not isinstance(remote_id, str) or not remote_id:
                raise ValueError("Missing remote id")
            conn.execute(
                "UPDATE scan_runpod_dispatch SET remote_id=%s WHERE job_id=%s",
                (remote_id, job_id),
            )
            log.info("Submitted scan %s", job_id)
        except (requests.RequestException, ValueError, KeyError, TypeError):
            log.warning(
                "Submission unconfirmed for %s; waiting for receipt or expiry without retrying",
                job_id,
            )


def main():
    logging.basicConfig(level=logging.INFO)
    secret = os.environ["SCAN_TRANSFER_SECRET"]
    if len(secret) < 32:
        raise ValueError("SCAN_TRANSFER_SECRET must contain at least 32 characters")
    endpoint = os.environ["RUNPOD_ENDPOINT_ID"]
    if not re.fullmatch(r"[A-Za-z0-9_-]+", endpoint):
        raise ValueError("Invalid endpoint id")
    root = storage_root(os.environ["SCAN_STORAGE_DIR"])
    database_url = os.environ.get("DATABASE_URL")
    if not database_url:
        database_url = (
            "postgresql://thriftwalk:"
            + quote(os.environ["POSTGRES_PASSWORD"], safe="")
            + "@postgres:5432/thriftwalk"
        )
    with (
        requests.Session() as session,
        connect(database_url) as conn,
    ):
        session.headers["Authorization"] = "Bearer " + os.environ["RUNPOD_API_KEY"]
        if not conn.execute("SELECT pg_try_advisory_lock(%s)", (LOCK_ID,)).fetchone()[
            0
        ]:
            raise RuntimeError("Another Runpod dispatcher is already running")
        # Losing this DB connection exits the process, releasing the singleton lock.
        while True:
            tick(conn, root, endpoint, secret, session)
            time.sleep(5)


if __name__ == "__main__":
    main()
