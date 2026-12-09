"""ScanJob helpers shared by the local worker and the Runpod dispatcher.

Keep this module lightweight (stdlib and psycopg only): the dispatcher image
ships only runpod_dispatcher.py and this file, without torch or the pipeline.

Columns keep their camelCase names, so they need quoting. Writes bypass
ZenStack here (plain SQL), which is why ScanJob has no client write policies.
"""

import re
import shutil
from pathlib import Path
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

import psycopg

JOB_ID = re.compile(r"[A-Za-z0-9_-]+")
# Where a relative SCAN_STORAGE_DIR starts: the folder above worker/, which is
# the repository root in development. The web app starts from the same place
# (scanStorageRoot in web/src/lib/scan-storage.ts).
REPOSITORY_ROOT = Path(__file__).resolve().parent.parent


def storage_root(setting: str) -> Path:
    """The folder a SCAN_STORAGE_DIR setting names.

    A relative setting does not depend on where the worker was started from, so
    the worker and the web app always end up in the same folder.
    """
    return (REPOSITORY_ROOT / setting).resolve()


def postgres_url(url: str) -> str:
    """DATABASE_URL carries Prisma's `?schema=public`, which libpq rejects."""
    parts = urlsplit(url)
    query = [(k, v) for k, v in parse_qsl(parts.query) if k != "schema"]
    return urlunsplit(parts._replace(query=urlencode(query)))


def connect(database_url: str) -> psycopg.Connection:
    """Open an autocommit connection whose clock reads UTC.

    The web app stores times as UTC in columns that carry no time zone. Postgres
    reads `now()` into such a column in the session's zone, so in any other zone
    the times written here would be hours off, and the web app would see a
    running scan as stalled (or a stalled one as running).
    """
    conn = psycopg.connect(postgres_url(database_url), autocommit=True)
    try:
        conn.execute("SET TIME ZONE 'UTC'")
    except BaseException:
        conn.close()
        raise
    return conn


def remove_job_folder(storage_root: Path, job_id: str) -> None:
    """Delete a scan's folder; ignores ids that aren't a single safe path part."""
    if JOB_ID.fullmatch(job_id):
        shutil.rmtree(storage_root / job_id, ignore_errors=True)


def remove_job_folders(storage_root: Path, job_ids: list[str]) -> None:
    for job_id in job_ids:
        remove_job_folder(storage_root, job_id)


def delete_photos(storage_root: Path, image_paths: list[str]) -> None:
    """Unlink the uploaded originals, never touching anything outside the root."""
    for rel in image_paths:
        path = (storage_root / rel).resolve()
        if path.is_relative_to(storage_root):
            path.unlink(missing_ok=True)


def complete(conn: psycopg.Connection, job_id: str, glb_path: str) -> bool:
    """Processing -> Completed. False if the scan was canceled or deleted."""
    result = conn.execute(
        """
        UPDATE scan_job
        SET status = 'Completed', progress = 100, "glbPath" = %s, "updatedAt" = now()
        WHERE id = %s AND status = 'Processing'
        """,
        (glb_path, job_id),
    )
    return result.rowcount == 1


def fail(conn: psycopg.Connection, job_id: str, message: str) -> None:
    """Processing -> Failed with the message stored verbatim."""
    conn.execute(
        """
        UPDATE scan_job
        SET status = 'Failed', error = %s, "updatedAt" = now()
        WHERE id = %s AND status = 'Processing'
        """,
        (message, job_id),
    )
