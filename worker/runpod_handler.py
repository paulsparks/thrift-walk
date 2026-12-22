"""One isolated scan per Runpod invocation; no database credentials on the GPU."""

import hashlib
import json
import logging
import tempfile
import time
from pathlib import Path
from urllib.parse import urlsplit

import requests

log = logging.getLogger("runpod-handler")
MAX_PHOTO_BYTES = 10 * 1024 * 1024
# Runpod stops the job after this long (executionTimeout in runpod_dispatcher).
JOB_SECONDS = 300
# Seconds to wait before each new try of a failed transfer. Together long enough
# for the web app to restart during a deploy.
RETRY_DELAYS = (1, 3, 8, 20)


def checked_url(value):
    # The trusted dispatcher supplies destinations; no worker origin config.
    if not isinstance(value, str):
        raise ValueError("Missing transfer URL")
    url = urlsplit(value)
    if (
        url.scheme != "https"
        or not url.hostname
        or url.username is not None
        or url.password is not None
        or not url.path.startswith("/api/scan-transfer/")
        or url.fragment
    ):
        raise ValueError("Expected an HTTPS scan-transfer URL without credentials or a fragment")
    return value


class TemporaryTransferError(RuntimeError):
    """A transfer failed in a way that may be gone on the next try."""


def transfer_error(exc):
    # Their messages quote the URL, token included, and Runpod logs them.
    temporary = isinstance(
        exc,
        (
            requests.ConnectionError,
            requests.Timeout,
            requests.exceptions.ChunkedEncodingError,  # cut off halfway
        ),
    )
    kind = TemporaryTransferError if temporary else RuntimeError
    return kind(f"File transfer failed ({type(exc).__name__})")


def with_retries(attempt, deadline):
    """Run `attempt`, again after each temporary failure while the job has time."""
    for delay in RETRY_DELAYS:
        try:
            return attempt()
        except TemporaryTransferError as exc:
            if time.monotonic() + delay >= deadline:
                raise
            log.warning("%s; trying again in %d s", exc, delay)
        time.sleep(delay)
    return attempt()


def transfer(method, url, **kwargs):
    # Never follow redirects with signed URLs, and never log their secrets.
    try:
        response = requests.request(
            method, checked_url(url), allow_redirects=False, timeout=(15, 120), **kwargs
        )
    except requests.RequestException as exc:
        raise transfer_error(exc) from None
    status = response.status_code
    if not 200 <= status < 300:
        response.close()
        kind = TemporaryTransferError if status == 429 or status >= 500 else RuntimeError
        raise kind(f"File transfer returned HTTP {status}")
    return response


def download(url, path, deadline):
    def attempt():
        # Opening the file again empties it, so a new try starts from nothing.
        with transfer("GET", url, stream=True) as response, path.open("wb") as out:
            size = 0
            try:
                for chunk in response.iter_content(1024 * 1024):
                    size += len(chunk)
                    if size > MAX_PHOTO_BYTES:
                        raise ValueError("Photo exceeds 10 MiB")
                    out.write(chunk)
            except requests.RequestException as exc:
                raise transfer_error(exc) from None

    with_retries(attempt, deadline)


def upload(url, body, deadline):
    # `body` is bytes, not a stream, so every try sends all of it. The web app
    # only puts a complete upload in place, so sending it twice is safe.
    with_retries(lambda: transfer("PUT", url, data=body).close(), deadline)


def handler(job):
    from diagnostics import ScanError

    try:
        return reconstruct(job)
    except ScanError as exc:
        log.warning("Scan failed: %s", exc)
        # Runpod marks the job FAILED and passes this string on as its "error".
        # For any other exception it puts its own JSON there, with a traceback,
        # so the dispatcher shows the player "user_message" and nothing else.
        return {"error": json.dumps({"user_message": str(exc)})}


def reconstruct(job):
    deadline = time.monotonic() + JOB_SECONDS
    import runpod

    from pipeline import run_pipeline
    from preview import generate_preview

    data = job.get("input", {})
    photos = data.get("photos")
    if not isinstance(photos, list) or not 3 <= len(photos) <= 20:
        raise ValueError("A scan requires 3 to 20 photos")
    outputs = data.get("outputs", {})
    for url in [
        *photos,
        *(outputs.get(k) for k in ("model.glb", "preview.png", "result.json")),
    ]:
        checked_url(url)
    with tempfile.TemporaryDirectory(prefix="scan-") as tmp:
        root = Path(tmp)
        paths = []
        for i, url in enumerate(photos):
            # DUSt3R filters filenames by extension before opening with Pillow.
            suffix = Path(urlsplit(url).path).suffix.lower()
            if suffix not in (".jpg", ".jpeg", ".png", ".heic", ".heif"):
                raise ValueError("Unsupported photo format")
            path = root / f"photo-{i}{suffix}"
            download(url, path, deadline)
            paths.append(path)
        model = root / "model.glb"
        run_pipeline(
            paths,
            model,
            report=lambda p: runpod.serverless.progress_update(job, {"progress": p}),
        )
        generate_preview(model)
        manifest = {}
        for name in ("model.glb", "preview.png"):
            body = (root / name).read_bytes()
            manifest[name] = hashlib.sha256(body).hexdigest()
            upload(outputs[name], body, deadline)
        # Durable completion receipt survives Runpod's short result retention.
        upload(outputs["result.json"], json.dumps(manifest).encode(), deadline)
        return {"uploaded": True}


if __name__ == "__main__":
    import runpod
    import torch

    from pipeline import load_model

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    logging.getLogger("pipeline").setLevel(logging.INFO)
    if not torch.cuda.is_available():
        raise RuntimeError("CUDA is required; refusing slow CPU fallback")
    load_model("cuda")
    runpod.serverless.start({"handler": handler})
