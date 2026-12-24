# Runpod scans

This integration runs one 3–20-photo MASt3R reconstruction per GPU worker.
The CPU dispatcher stays on the app server, polls PostgreSQL, and submits up to
three scans. Runpod runs 0–3 workers. Only signed photo/output URLs leave the
app server; database credentials and the transfer signing secret stay there.

## Build and publish

The existing queue endpoint is `thrift-walk-scans` (`rzkm43jcdkixzj`). Its v9 worker uses job-supplied signed transfer URLs without an origin environment variable, and projects original photos into a 1024×1024 UV texture. [endpoint.json](endpoint.json) records the pinned image and scaling configuration. Normal Ubuntu updates reuse this endpoint and image.

For a **worker code change**, build from the checkout root using a fresh version tag, run the image build's photo-projection tests and CPU texture/preview smoke tests, then publish the tested image. For example, for the release following v9:

```sh
image=ghcr.io/paulsparks/thrift-walk-worker:runpod-v10
docker build --platform linux/amd64 -f worker/Dockerfile.runpod -t "$image" .
docker push "$image"
```

Use the digest printed by the successful push to update only the image on the existing endpoint. Preserve the private registry credential, worker environment, GPU selection, North American data centers, and 0–3 worker limits. Read back the endpoint image and record the same digest in `endpoint.json`. Keep the previous digest for rollback. The app host does not pull or build this GPU image.

The Dockerfile pins MASt3R source and model revisions and includes weights at `/opt/model`, Blender, Open3D, CUDA/PyTorch and compiled RoPE kernels. The endpoint has 20 GB container disk for runtime files and needs no persistent GPU volume.

The v6 image was published on 2026-11-22 and deployed as endpoint version 13
with a 300,000 ms execution timeout. Endpoint read-back confirmed the new digest
and preserved GPU, registry, scaling and placement settings. Build-time texture
and preview smoke tests and nine analytic photo-projection tests passed. Worker
`mcwhls1237os72` pulled the v6 digest and its system logs reported ready.
Defaults
are now 6000 triangles, 10/2 smoothing passes, and eight Poisson threads. MASt3R
stride remains 8. Original-photo projection uses CUDA, recovered camera poses,
crop/EXIF correction, and depth/confidence visibility checks; unseen texels keep
dense surface colors. A fresh live scan is needed to assess real-photo coverage,
seams, GPU memory and total latency. The packaged Blender 3.0.1 attempted runtime
CUDA compilation with an unsupported toolkit in v5; v6 sets CPU previews to
avoid that stall. Previous v5 image for rollback (image-only update, but restores
the preview compilation risk):
`ghcr.io/paulsparks/thrift-walk-worker@sha256:5e4b7a92d822667c7d059a9f6eb3c5e5995a6790c499e9b6f4244e9aeb0261cf`.

## App-server configuration

Use the existing deployment directory layout in the [Ubuntu deployment guide](../README.md).
Set these in its private `.env.production` (do not commit or paste credentials):

- `RUNPOD_API_KEY`: key permitted to invoke the selected endpoint.
- `RUNPOD_ENDPOINT_ID`: the existing endpoint ID.
- `PUBLIC_ORIGIN`: reuse the public HTTPS app origin already used by the main
  Compose configuration; required, with no default.
  The website and Caddy read it too. Use an origin only: no path, credentials,
  query, fragment or trailing slash (a trailing slash breaks the site). For example:
  `PUBLIC_ORIGIN=https://app.example.com`.
- `SCAN_TRANSFER_SECRET`: dedicated random secret, at least 32 characters.
  Generate it locally with `openssl rand -hex 32`.
- `SCANS_DIR`: optional path; defaults to `./storage/scans` beside the main Compose file.

The four runtime variables above are also declared in both `secretspec.toml`
profiles for commands launched through SecretSpec. `PUBLIC_ORIGIN` is required
in both profiles, with no default. The other three are optional for local scans;
the Runpod Compose overlay and processes require all four. Declarations do not populate `.env.production` or the
Runpod endpoint automatically. `SCANS_DIR` is a Compose-only host path setting;
the application uses `SCAN_STORAGE_DIR` inside the container instead.

Prepare the scan directory owned by UID/GID 1000:1000, mode 750. It is shared
between web and dispatcher and must be backed up. Existing scans must be copied
here before switching backends. Stop the old local `worker-s`; it must not run
alongside the Runpod dispatcher because its recovery logic assumes sole ownership.
The database migration adds a private `scan_runpod_dispatch` journal table.

Select the base and overlay files with `COMPOSE_FILE` in `.env.production` as shown in the Ubuntu guide. Use that same env file on every Compose invocation:

```sh
docker compose --env-file .env.production config -q
docker compose --env-file .env.production config --services
docker compose --env-file .env.production up -d --build --wait
```

The dispatcher acquires a PostgreSQL
advisory lock so a second dispatcher cannot submit duplicate jobs. It exits on
DB connection loss; Compose restarts it and it resumes polling journaled jobs.
The web and dispatcher must use exactly the same transfer secret.

The dispatcher builds signed photo and output URLs from `PUBLIC_ORIGIN`.
The GPU handler uses those job-supplied URLs without an origin environment
variable or hostname allowlist. It checks HTTPS and the `/api/scan-transfer/`
path and does not follow redirects. The web app validates the signed tokens.

When upgrading from the origin-checking handler, rebuild and deploy the GPU
worker image. The endpoint no longer needs `PUBLIC_ORIGIN` or `SCAN_APP_ORIGIN`.
The dispatcher reads `PUBLIC_ORIGIN` at startup; restart it after changing the
value. Compose reads it from `.env.production`; direct Python execution needs it
exported in the shell (Python does not load `.env` files automatically).
Transfer URLs expire after the one-hour queue/execution TTL plus a minute. Do
not log query strings for this route in a proxy or observability service. The
supplied Caddyfile blacks out the token in its own log.
The normal job execution limit is 5 minutes, including downloads and previews.
The signed upload route streams bounded files to a temporary name, then renames
atomically. The worker uploads a checksum receipt last; the dispatcher verifies
both artifacts before publishing the scan. This receipt survives Runpod's result
retention window. Original photos are removed only after success. Failed scans
retain photos until the user deletes the scan.

Progress 1% means the dispatcher claimed the scan, not that a GPU started it.
The UI labels this as waiting for the scanner. Definite submission rejections
fail immediately with their HTTP status. Unconfirmed submissions are never
resubmitted automatically (that could buy duplicate work). Scans with no
observed startup fail after 3 minutes; the total cloud deadline remains one
hour plus a minute. Website polling and admission checks also expire stale
scans, so a stopped dispatcher cannot leave users blocked indefinitely.

Users can cancel Pending/Processing scans or delete them directly. Cancellation
immediately makes the scan terminal and revokes transfer access. The dispatcher
retries remote cancellation from a journal that survives scan deletion, including
when deletion races with submission. A lost submit response has no remote ID to
cancel; its signed transfers are still revoked and Runpod's TTL bounds the job.
Remote cancellation requires the dispatcher to be running. Late uploads and
progress/results cannot republish canceled/deleted scans. Scans used by store
items remain protected from deletion. A canceled scan's files are removed at
once if it was still waiting, otherwise when the dispatcher has stopped its
remote job; the scan stays in the list until the user deletes it. Orphan
dispatch records are pruned one day after their TTL.

Apply migration `20261122000000_scan_cancellation` and rebuild/restart **both web
and scan-dispatcher** together. This changes the scan enum and preserves the
journal when a scan is deleted. No GPU image change is needed. The dispatcher sends a five-minute per-job
execution timeout; the checked-in endpoint configuration uses the same default.
The local worker also needs a restart: it now supervises reconstruction in a
child process, checks cancellation every second, and kills stalled work after
5 minutes (including Blender subprocesses).

### Investigation (2026-11-22)

A read-only check of endpoint `rzkm43jcdkixzj` reported 16 completed, 3 failed,
1 retried, 0 queued and 0 running jobs. Available worker logs showed a successful
startup and reconstruction activity, but did not identify the historical failure
cause. These reads do not establish the reported 30–50% failure rate. The code
confirmed that every submission started at 1%, including queued, rejected and
unconfirmed submissions; all rejection types previously waited for the one-hour
TTL. Expiry depended entirely on the dispatcher, while local reconstruction had
no execution deadline. Dispatcher logs now distinguish definite HTTP rejections
from unconfirmed submissions and startup timeouts without logging signed URLs.
If stalls persist after rollout, correlate the affected scan IDs with dispatcher
logs and their `scan_runpod_dispatch.remote_id` to inspect the exact cloud job.

## Verification

```sh
.devenv/state/venv/bin/python -m unittest discover -s worker -p 'test_runpod*.py'
cd web
pnpm exec tsx --test scripts/scan-transfer.test.ts
pnpm run typecheck
```

After the app and endpoint are deployed, submit one real 3–20-photo scan through
the app. Confirm Completed, download the GLB, view its preview, and verify that
originals are removed. Submit two scans to verify isolation. Observe worker count
returning to zero after the five-second idle window, and never exceeding three.
GPU memory sizing (24 GB VRAM) remains provisional until that live test passes.
An image build and mocked adapter tests do not establish reconstruction quality.

The v7 image was published on 2026-11-22 and deployed as endpoint version 14.
Read-back confirmed the image digest recorded in endpoint.json; the release diff
changes only the image. GPU selection, registry, scaling and timeout are unchanged.
The image passed 13 photo-projection/depth-visibility tests and both texture and
preview smoke tests. It accepts up to 20 photos, uses 12000 triangles and 2/0
smoothing, omits synthetic bottom caps, restricts hole repairs to 1% of object
size, and rejects surfaces contradicted by multiple camera depths on GPU.
Runpod reported 100% of listed workers on release 14; they were still
initializing/extracting the image at the last readiness check (zero unhealthy).
No real scan was submitted during this deployment.
Only Runpod was deployed: the web app and dispatcher still need their source
updates deployed to enable the 20-photo upload limit end to end. A fresh cannon
scan remains necessary to verify real reconstruction quality.
Rollback image (v6):
`ghcr.io/paulsparks/thrift-walk-worker@sha256:3a54c431ead41447adc1b4dc870501be1345b9ecf2f7c4416f0aa53563c8c9b3`.

Corrective v8 release (endpoint version 15), deployed 2026-11-22: restore 6000 triangles, 10/2 smoothing and support-plane
bottom closure; disable depth carving by default; limit hole repairs to 5% of
object size. Photo projection now interpolates visibility maps, feathers marginal
projections into the fallback and uses smooth normals across triangle/UV seams.
The supplied cannon and tissues v7 outputs showed regressions; a new real scan
is required to validate this corrective release.

The v8 image passed 16 photo/depth regression tests and texture/preview smoke
tests during its build. The local worker suite passed 45 tests. Endpoint read-back
confirmed the new digest; only the image changed. Web and dispatcher were not
deployed.
Worker `yrgbzawu7uimf9` pulled the v8 digest and its system log reported
`worker is ready`. This is startup verification, not a real-scan quality test.

V9 was deployed on 2026-11-22 as endpoint release 16 (image-only change,
confirmed by read-back). It repairs simple nonplanar corner boundaries up to
20% of model size, while retaining the 5% limit for planar holes. On the supplied
tissues_4 mesh, repair added 26 triangles and left no boundary edges. Texture
baking now checks visibility against the final mesh using batched Open3D rays,
rather than using the coarse learned depth/confidence maps as texture cutouts.
Photo sampling/scoring remains on CUDA. A local 300k-ray check took 0.029s;
production timings and a fresh photo reconstruction still need verification.
Local suite: 46 tests passed. Image build: 17 projection/visibility tests and
texture/preview smoke tests passed. Only Runpod was deployed.
