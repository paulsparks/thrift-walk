# Thrift Walk

## Ubuntu deployment with Docker Compose

Follow the [Ubuntu deployment guide](deploy/README.md) for first install, upgrades,
first-admin setup, backups, and restore. It covers both an in-checkout install
and a server with the Compose file one directory above the checkout. For 3D
scans, enable the [Runpod overlay](deploy/runpod/README.md) before starting
the app. The Ubuntu server runs the CPU dispatcher; reconstruction runs on the
existing GPU endpoint. Keep PostgreSQL, image storage, scan storage, and the
private deployment environment together in backups.

## Getting Started with Development

### Prerequisites

The following environment configuration is necessary:

- Linux or [WSL 2](https://learn.microsoft.com/en-us/windows/wsl/about)
- [Nix Package Manager](https://nixos.org/download/)
- [Devenv](https://devenv.sh/getting-started/)

Install the recommended VSCode workspace extensions (under `./.vscode/extensions.json`).
These are necessary for formatting, linting, Typescript integration, Godot integration, etc.

### Environment Activation

See [Prerequisites](#prerequisites) for the necessary system dependencies.

Once you are in an environment with Nix and devenv installed, you can run `devenv shell` to activate the environment. Devenv will do this automatically if you [enable auto activation](https://devenv.sh/auto-activation/).

### Project-Specific Setup

#### Web

The project needs some background services (like Postgres) to operate fully.
These can be started by running `devenv up -d` to start the _services_ in a
detached state. These can be stopped by running `devenv processes down`.

Configure `secretspec` by running `secretspec config init` and select `env`, then `development` as the profile using the interactive prompt. Then run the following `secretspec config provider add env "env://"` and `secretspec config provider add dotenv "dotenv://"`.

Once you have the necessary background services running and secretspec configured, the application can be started in development mode by applying database migrations with `pnpm-s migrate` and then running `pnpm-s dev`. Note that the `pnpm-s` command is the same as the normal `pnpm` command, but with secrets injected into its environment via `secretspec`. Only commands that need secrets should be run with `secretspec run -- <cmd>` and/or `pnpm-s`.

The development profile uses `http://localhost:9000` as the public origin. With
Next.js running on port 3000, start the temporary proxy from the repository root:

```sh
secretspec run -- node scripts/dev-proxy.mjs
```

Open [http://localhost:9000](http://localhost:9000). The same proxy forwards
`/game-socket` to the dedicated Godot server on port 8080. See the storefront
guide below for server setup and browser export instructions.

Hold **Ctrl** to crouch (matching `city-game`): lower the camera and move at
2.5 units/second. Release to stand when there is room overhead; sprinting does
not override crouch speed. The server checks headroom, clients predict crouching
immediately, and other players see the shortened body and lowered nameplate.
Rebuild both browser and dedicated-server exports together when updating this
movement protocol. Run its physics and local WebSocket regression check with:

```sh
godot --headless --path game res://tests/crouch_smoke.tscn
```

The server sends where players are as one packed message per client per tick
(`Server.sync_player` and `Server._player_states` in
`game/scripts/server/server.gd`). It carries only the players who moved,
turned or changed stance, plus the receiving player's own state, and everyone
once a second and whenever someone walks in.
`godot --headless --path game res://tests/snapshot_smoke.tscn` checks it.

After signing in, users enter a six-digit approval code to unlock their account.
Approved admins can generate, copy, and delete unused codes in **Profile → Admin**. Codes stay valid until
redeemed, and each code approves one account. The approval migration enables
existing admins. On a fresh database, sign up first, then have the database
operator set that specific account’s role to Admin and its approved flag to true.

##### Mailing list

The footer's **Join the market** form adds an address to a mailing list for
product updates. Only signed-in, approved members can use it (on the signed-out
Terms and Privacy pages it asks them to sign in). It POSTs `{ email }` as JSON
to `/api/newsletter` (`web/src/app/api/newsletter/route.ts`), which checks the
Origin like `/api/market` does, takes JSON only (up to 2 KB) and answers the
same "you're on the list" message whether or not the address was already there.
Addresses are trimmed, lower-cased and checked against a deliberately plain
pattern (at most 254 characters). Signing up is limited to 5 a minute per
account and 20 a minute per IP address. Signing up an address that
unsubscribed puts it back on the list with its old unsubscribe link. The code
is in `web/src/lib/newsletter.ts`; rows are `NewsletterSubscriber`
(`newsletter_subscriber`, migration `20261218000000_newsletter`), with no access
through `/api/model`, and they go with the account of the member who added them.

Each address gets one welcome email, the first time it joins: what ThriftWalk
is, links to `/play`, `/my-store` and `/my-store/upload`, what the list is for,
the contact details from `SITE_DISCORD_URL` / `SITE_CONTACT_EMAIL`, and its
unsubscribe link, in the body and as `List-Unsubscribe` /
`List-Unsubscribe-Post` headers. The email is in
`web/src/lib/newsletter-welcome.ts` (HTML built from table cells with no
images, since the site's pictures need a session, plus a plain-text part).
`sendWelcome` in `newsletter.ts` runs after the response (Next's `after`), so a
slow mail server never holds up the signup and the answer takes as long
whether the address was new or not. It claims the send by setting
`welcomeSentAt` (migration `20261218010000_newsletter_welcome`) only while it
is empty, so an address is welcomed at most once ever: signing up again, also
after unsubscribing, sends nothing, and two signups at once send one email.
That also means a member who types someone else's address can cause one
email to it, never more. If sending fails the claim is cleared and the next
signup of that address tries again; if email isn't set up at all the address
is not claimed.

All of the site's email goes through `sendEmail` in `web/src/lib/email.ts`,
which reads its settings on every send: with `SMTP_HOST` set it sends by SMTP
(`SMTP_PORT`, default 587, `SMTP_SECURE`, `SMTP_USER`, `SMTP_PASS`,
`EMAIL_FROM`; it gives up after 10 s without a connection or 20 s of
silence), otherwise with
`EMAIL_OUTBOX_DIR` set it writes each message as a `.eml` file there
(development default `storage/outbox`, from the repository root; open one in
any mail app), and with neither it sends nothing and says so to the caller.
Password reset links use it too when `RESET_EMAIL_WEBHOOK_URL` is empty, and
the sign-in page offers **Forgot password?** when either route works. The
[deployment guide](deploy/README.md) explains how to send through the team's
Gmail account with an app password.

Admins see the list at **/admin/newsletter** (everyone else gets a 404): a
count, each address with the date it joined, when its welcome email went out
and its unsubscribe link, **Copy all** and **Download CSV** (with a
`welcome_sent_utc` column). **Send me a test** sends the welcome email, marked
as a test, to the admin's own account address only (twice a minute at most)
and doesn't change the list. Other emails to the list are sent by hand, and
each must carry that address's own link, `/api/newsletter/unsubscribe?token=...`, which works
signed out. Opening it changes nothing (mail scanners fetch links); it shows a
page with an **Unsubscribe** button that POSTs back. Mail clients can
unsubscribe in one click (RFC 8058) if the email has the headers
`List-Unsubscribe: <link>` and `List-Unsubscribe-Post: List-Unsubscribe=One-Click`.
Tokens are 32 random bytes and are looked up by their SHA-256.

```sh
# Needs a disposable Postgres server on a 554xx port (the test creates and
# drops its own database there). It also covers the welcome email and the
# password reset email, through a temporary outbox folder.
cd web && DATABASE_URL="postgresql://postgres@127.0.0.1:55432/postgres?schema=public" pnpm test:newsletter
```

#### Worker (3D scanning)

Uploaded item photos are turned into `.glb` models by a Python worker in
`worker/` (MASt3R for reconstruction, BiRefNet for the item's outline in each
photo, Open3D for cleanup and meshing). The web
app queues local development jobs in Redis. The Runpod deployment uses PostgreSQL instead. A CUDA GPU is strongly
recommended; MASt3R on CPU takes minutes per scan. On WSL 2 the GPU comes from
the Windows NVIDIA driver, so no Linux driver install is needed.

One-time setup, from the repo root inside `devenv shell`:

```bash
# MASt3R (and its DUSt3R submodule) and BiRefNet, pinned as git submodules.
git submodule update --init --recursive
# If your checkout has no worker/mast3r gitlink, install the worker image's pinned revision:
if [ ! -f worker/mast3r/requirements.txt ]; then
  git clone https://github.com/naver/mast3r.git worker/mast3r
  git -C worker/mast3r checkout f5209afc300cec36239a7ac992263f36847bbba0
  git -C worker/mast3r submodule update --init --recursive
fi
if [ ! -f worker/birefnet/models/birefnet.py ]; then
  git clone https://github.com/ZhengPeng7/BiRefNet.git worker/birefnet
  git -C worker/birefnet checkout 7982911c8eaf343995f73bf7d73f48a9a0e4fef6
fi

# PyTorch first. Pick the build that matches your CUDA version from
# https://pytorch.org/get-started/locally/ (cu128 shown here).
pip install torch torchvision --index-url https://download.pytorch.org/whl/cu128

pip install -r worker/mast3r/requirements.txt
pip install -r worker/mast3r/dust3r/requirements.txt
pip install -r worker/requirements.txt
```

Then, with `devenv up -d` running, start the worker with `worker-s`. Scan photos
and finished models are stored in `SCAN_STORAGE_DIR` (see `secretspec.toml`). It
defaults to `storage/scans` in the repository (ignored by git), so scans
survive a restart of the services or of the machine. A relative path starts at
the repository root for both the web app and the worker; production uses an
absolute path. Don't point it at `/tmp`: that is cleared on restart, and the
scanned items in players' inventories would be left without their models. The
MASt3R and BiRefNet model weights download from Hugging Face on first use
(BiRefNet's are 444 MB, at the revision pinned in `worker/outline.py`).

Model size and smoothness can be tuned with environment variables when starting
the worker, for example `SCAN_TARGET_TRIANGLES=2000 worker-s`:

- `SCAN_TARGET_TRIANGLES`: simplification target (default 6000; tiny hole repairs can add a few triangles)
- `SCAN_SMOOTHING`: surface smoothing before simplification (default 10, 0 = off)
- `SCAN_VERTEX_SMOOTHING`: final smoothing of the low-poly mesh (default 2, 0 = off)
- `SCAN_MESHER`: how the surface is built. `carve` (default) fuses the photos'
  depth maps; `poisson` rebuilds it from the points alone, as before.
- `SCAN_CARVE_CELLS`: carving resolution, in cells along the item's longest
  side (default 200). More cells did not help on test scans: the depth maps
  disagree by more than a cell already.
- `SCAN_POISSON_THREADS`: CPU threads for Poisson reconstruction (default 8, minimum 1)
- `SCAN_OUTLINES`: `1` (default) outlines the item in each photo with BiRefNet
  and uses the outlines to find and shape it; `0` scans without them, which is
  also what happens when BiRefNet is not installed or fails (the log says so).
- `SCAN_OUTLINE_MODEL_PATH`: BiRefNet's `model.safetensors`, or a folder
  holding it, to use in place of the download.
- `SCAN_SUBSAMPLE`: MASt3R sampling stride, `8` (default) or `4` (denser,
  more memory/compute). Applied to both alignment and dense-point extraction.
- `SCAN_PREVIEW_DEVICE`: `AUTO` (default: try OptiX, then CUDA, then CPU),
  `CPU`, `CUDA`, or `OPTIX`. Explicit GPU choices fail if unavailable; AUTO
  retries on CPU if GPU rendering fails. Requires a Blender build with that
  GPU backend; logs show which backend actually rendered the preview.
  The Runpod image sets `CPU` until its older Blender build is replaced, avoiding
  unsupported CUDA kernel compilation during a scan.

Scan textures now project the original, EXIF-corrected uploads into the 1024px
atlas using the reconstructed cameras. Resize/crop offsets are undone when
sampling the full-resolution photos. Projection, depth/confidence visibility
checks and bilinear sampling run on the worker's CUDA device, one photo at a
time in bounded atlas chunks. The best front-facing, well-resolved valid view
supplies each texel; unseen or uncertain regions retain dense surface colors.
Logs report original-photo coverage and `photo_projection` time. Camera/depth
errors can still cause seams or artifacts at thin edges; this does not invent
detail for unseen surfaces. Geometry cleanup and UV unwrapping remain on CPU.

What keeps the texture sharp and even:

- Each texel takes its detail from the one photo that sees it best, but
  exposure and white balance are averaged over every photo that sees it, so a
  change of photo no longer shows as a lighter or darker patch.
- Texels near a silhouette, a depth step or the edge of a photo give way to
  photos that show them head on, and a photo whose own depth map disagrees
  with the mesh at a texel is not used there.
- Faces no photo shows shrink in the atlas, which leaves more texels for the
  faces that were photographed (about 75% of the atlas is used, up from 57%).
- The texture is stored as JPEG (quality 92), which makes the `.glb` less
  than half the size. `SCAN_TEXTURE_FORMAT=png` keeps exact pixels, and
  `SCAN_TEXTURE_SIZE` (512, 1024, 2048 or 4096; default 1024) sets the
  resolution. The game holds each placed model's texture uncompressed in
  video memory (about 4 MB at 1024, 16 MB at 2048).

A side that the photos only show at a glancing angle still comes out soft:
more photos of that side are the fix, not a setting.

Worker logs include `scan_timing` JSON records with stage name, wall seconds,
CPU seconds (including completed child processes), and success/error status.
GPU stages synchronize at their boundaries for meaningful wall timings.
Timings are nested: do not sum `pipeline`, `reconstruction`, or `texture_export`
with their child stages. `preview` is separate from `pipeline`. CPU seconds can
exceed wall seconds when multiple cores are busy. `scan_resources` reports CPU
affinity and the cgroup v2 CPU quota when available; it is not a utilization
sample or a GPU profiler.

To compare quality on the same 3–20 photos, run from the repository root on a
CUDA worker (replace `photos/*.jpg` with the actual input paths):

```bash
SCAN_SUBSAMPLE=8 SCAN_TARGET_TRIANGLES=3000 SCAN_SMOOTHING=40 SCAN_VERTEX_SMOOTHING=10 \
  python worker/pipeline.py photos/*.jpg -o comparison/baseline/model.glb
SCAN_SUBSAMPLE=4 SCAN_TARGET_TRIANGLES=3000 SCAN_SMOOTHING=40 SCAN_VERTEX_SMOOTHING=10 \
  python worker/pipeline.py photos/*.jpg -o comparison/dense/model.glb
SCAN_SUBSAMPLE=4 SCAN_TARGET_TRIANGLES=6000 SCAN_SMOOTHING=10 SCAN_VERTEX_SMOOTHING=2 \
  python worker/pipeline.py photos/*.jpg -o comparison/detail/model.glb
```

Compare baseline versus dense first to isolate stride, then dense versus detail
to assess detail retention and noise. Compare silhouettes, holes, texture
alignment, file size, stage timings, and peak VRAM (monitor on the CUDA host).
Repeat runs and separate model-loading time from reconstruction time. These
commands export models; preview generation can be timed separately using the
`generate_preview` command below. All three runs use original-photo texturing;
the first run reproduces only the old geometry settings. Stride remains 8 by
default; the current defaults are 6000 triangles and 10/2 smoothing passes.

Models come out closed (no holes). The table or floor is found and removed
whether it is hard or carpeted, and the item is sampled at a resolution set by
its own size rather than by how much floor the photos show.

The surface is carved out of a block (`worker/volume.py`). A grid is laid over
the item, standing on the table, and every photo's depth map votes on each
cell: empty where the photo sees past it, surface where the photo measured
something there, and no opinion where the cell is hidden. Cells nobody could
see stay solid, so the model has a flat base where it stood and no holes
anywhere else, and space that any two photos saw through is removed, which
keeps gaps open (between a table's legs, under a cannon's barrel) that the
older mesher filled in. A photo whose depths disagree with the others (it sees
through surfaces they measured) counts for half; the log line `Share of the
other photos' surfaces each photo sees through: ...; doubted photos: ...`
names them. MASt3R drops pixels whose depth a surer photo contradicts; those
never count as surface, but they may still clear space where no photo measured
anything, which is what keeps stray strands from hanging off the item. Thin
parts such as wheel spokes come out, with gaps: the photos' depth maps do not
agree closely enough there to get every one.

Each photo also gets an outline of the item (`worker/outline.py`): BiRefNet,
a segmentation model, marks the pixels that show the item and not what it
stands on or among. It runs in a process of its own once MASt3R is done,
because its code and MASt3R's use the same module names; on an RTX 5070 Ti
that added 9 to 23 s to a scan of 9 to 20 photos. The outlines are
used three ways. The item's points are the
ones most photos outline, wherever the item is in the frame and however much
else the photos caught, so a bottle on a cluttered counter comes out as the
bottle. A cell that two photos show as background is empty and takes no
measured surface, which cuts away neighbours and backdrop. And the model must
cover the outline in every photo: where carving left it short, the photos saw
through the item, as they do with clear glass (they measure the far side or
the label from behind), and the thick parts of what the outlines enclose are
made solid again. That last step needs photos from well apart; outlines from
one side say nothing about how far back an item goes. The log lines `Outlined
the item in N of M photos` and `Outline pixels the carved model left bare:
...; of the outlines' volume made solid again: ...` show what was done. A
photo whose outline holds almost nothing or almost everything goes without
one, and with fewer than three outlined photos none are used. Known limits: a
thin-walled open container (a cup) comes out filled, thin fabric shot from
badly matched photos comes out too thick, and an item among others on a shelf
shot from one side still fails.

Next to the floor the texture is guarded twice. A photo pixel that the photo's
own depth map places on the floor never colours a part of the item above the
floor, which stops carpet or table showing up between thin parts; along the
foot of the item (the lowest 30% of its height) that also covers pixels within
two of the floor, because photos land a pixel or two off. And where no photo
shows the surface at all near the floor, the colour comes from a scanned point
straight above that is clear of the lowest 30% of the item, not from pile or
shadow just above the floor. A part that lies along the floor, with nothing
above it, keeps the colour of its own points.

If the carved surface is less than half the item's size (the photos' depths
contradict each other), or with `SCAN_MESHER=poisson`, the surface is rebuilt
from the points alone with Poisson reconstruction, which rounds off thin parts
and fills gaps. There, `SCAN_POISSON_DEPTH` (6 to 9, default 7) sets the
surface detail before simplification; 8 is slightly crisper on
well-photographed sides and noisier on the others. Either way, any opening
left after simplification is capped; the log line `Surface has N opening(s)
before simplification` shows how much capping was needed.
`python -m unittest test_volume` in `worker/` checks the carving on made-up
items with exact depth maps.

Reconstruction is faster without touching MASt3R itself: its descriptor
matching, which spent longer on bookkeeping than the network spent on the
photos, is replaced at run time by a search that scores whole rows at once
and returns the same matches (`_fast_matching` in `pipeline.py`;
`test_mesh.MatchingTests` checks the result against upstream's). On eight
test photos with an RTX 5070 Ti, a scan went from about 47 s to about 33 s,
`forward_mast3r` from 24 s to 10 s. Photo projection uses
batched mesh ray visibility instead of learned depth/confidence cutouts during
texture baking, with smooth normals and CUDA photo sampling. The ray queries
run on CPU and are timed as `texture_mesh_visibility`. Standalone projection
without a mesh retains the depth/confidence fallback. Occlusion checks remain;
this does not remove lighting already present in photos or recover missing depth
detail. Twenty-photo scans compare 190 pairs and take longer than small sets.
Rebuild/redeploy the worker image
to apply code changes; deployment CPU/GPU capacity is not changed by these knobs.

Note that MASt3R's code and weights are released for non-commercial use.
BiRefNet's code and weights are MIT-licensed.

Python code in `worker/` is formatted and linted with [ruff](https://docs.astral.sh/ruff/)
(configured in `worker/ruff.toml`; MASt3R and BiRefNet are excluded). It's included in the
devenv shell, and the recommended VS Code extension formats on save. To run it
by hand:

```bash
ruff format worker
ruff check --fix worker
```

#### Store items from scans

In **My Stores → Add item** (or **Edit**), choose **3D scan model** and select
one of your completed scans. Image items still use a picture frame; scan items
use the model itself, including during placement, with the same item inspection
and listing controls. Models rest on the tables in your stall; image frames go
on its walls. A new scan faces the way its first photo saw it (squared to its
sides when it is box-shaped). Placed without turning, a model shows that front
to the aisle side of its table; scroll or TURN L/TURN R turns it in 15° steps,
then click to place. Models retain their proportions. Changing media type returns
an already-placed item to inventory so it can be placed on the correct surface. A scan attached to an item cannot be deleted until
the item is changed or removed.

Apply the database migration from `web/` with `pnpm-s exec zen migrate deploy`
and rebuild the browser/dedicated game exports when updating an existing setup.
The web server and worker must share `SCAN_STORAGE_DIR`: listed models are
served from there; unattached scans remain private.

The worker UV-unwraps the simplified mesh with Blender and projects the original
photos into a 1024×1024 base-color texture embedded in the GLB (as JPEG), using
dense surface colors for regions without a reliable photo view.
The worker uses Blender (included in `devenv`, or set `BLENDER_BIN`) to render
an 800×800 transparent PNG after reconstruction, before marking the scan complete.
Each scan stores `<id>/model.glb` and `<id>/preview.png`. The PNG is used in the
store, scan picker, profile, and game inventory/details. To backfill an existing
model without rerunning reconstruction, run from `worker/`:
`python -c 'from pathlib import Path; from preview import generate_preview; generate_preview(Path("/path/to/scan/model.glb"))'`.
Scans made before new scans faced their first photo keep whatever turn they
had; `python orient.py` in `worker/` turns them by hand and renders their
previews again (see the docstring in `worker/orient.py`). It needs the worker's
packages and Blender, so for a scan on a server, run it here on a copy of the
scan's folder ("Turn an older scan" in `deploy/README.md`).

An account can upload at most 200 images in 24 hours (`DAILY_UPLOAD_LIMIT` in
`web/src/lib/market/media.ts`). The cleanup job (`pnpm media:cleanup` in
`web/`, `dc run --rm cleanup` in a deployment) removes old unattached images,
expired rate-limit buckets, and request receipts older than a day; a retry
comes within minutes, so a day-old receipt is no longer needed. A Pending scan
that never got its photos (the web server stopped while saving them) is
removed after an hour (`web/src/lib/scan-lifecycle.ts`).

Regression checks: the `test:market` script requires `DATABASE_URL` to point
to a disposable PostgreSQL service on a 554xx port (55432 by habit); the
`test:tokens`, `test:newsletter`, `test:leaderboards` and `test:auth` scripts
need the same. The model/interaction and
mall/stall, chat, touch-control, scenery-merging, movement-snapshot,
game-server, packet-limit, item-media, menu-flow, casino, roulette-wheel,
card-table and poker smoke tests run without a backend (some start a small
stand-in backend of their own on a local port in the 18xxx range):
`godot --headless --path game res://tests/scan_model_smoke.tscn`,
`godot --headless --path game res://tests/stall_smoke.tscn`,
`godot --headless --path game res://tests/chat_smoke.tscn`,
`godot --headless --path game res://tests/touch_smoke.tscn`,
`godot --headless --path game res://tests/touch_fingers_smoke.tscn`,
`godot --headless --path game res://tests/batch_smoke.tscn`,
`godot --headless --path game res://tests/snapshot_smoke.tscn`,
`godot --headless --path game res://tests/server_smoke.tscn`,
`godot --headless --path game res://tests/guard_smoke.tscn`,
`godot --headless --path game res://tests/media_smoke.tscn`,
`godot --headless --path game res://tests/ui_flow_smoke.tscn`,
`godot --headless --path game res://tests/casino_smoke.tscn`,
`godot --headless --path game res://tests/wheel_smoke.tscn`,
`godot --headless --path game res://tests/cards_smoke.tscn`,
`godot --headless --path game res://tests/takeback_smoke.tscn`,
`godot --headless --path game res://tests/tables_smoke.tscn`,
`godot --headless --path game res://tests/poker_smoke.tscn` and
`godot --headless --path game res://tests/holdem_smoke.tscn`.
The worker's own tests run from `worker/` with
`python -m unittest discover -p "test_*.py"`.

#### Game

Development for the Game will take place in **Godot 4.7**.

Make sure to use Visual Studio Code as your editor:

- Editor > Editor Settings > Text Editor > External
- Exec Path: (Your VSCode executable path)
- Exec Flags: {project} --goto {file}:{line}:{col}
- Use External Editor: On

##### The mall (`retro_mall.tscn`)

The game world is `game/scenes/maps/retro_mall.tscn`: a lobby where players
spawn, a concourse with ten stalls, five on each side, and a casino through
the lobby's entrance doors (see Casino below). The dedicated server
loads this scene, and the backend knows it as world `retro_mall` (`WORLD_ID` in
`game/scripts/server/server.gd` and `web/src/lib/market/validation.ts`).

- **Player spawns** are the `Marker3D` nodes in the `spawn_point` group (under
  `SpawnPoints`). Move or add markers to change where players appear.
- **Stalls** are instances of `scenes/objects/store/stall.tscn` under `Stalls`,
  each with its own `number` (1–10). A stall has three tables in a U, a picture
  board on each of its three walls, the name board over its entrance, and a
  sign on a stand beside the entrance.
- **Adding a stall:** place another instance, give it the next `number`, and
  raise `STALL_COUNT` in `validation.ts` to match. The backend rejects stall
  numbers above `STALL_COUNT`.

##### Claiming a stall

Items can only be placed in a stall the player has claimed.

- Walk up to a stall's sign and press the interact key (**E**). If the stall is free,
  the game lists the player's stores (the ones created on the website, at most
  three) and the player picks which one to open there. The name board then
  shows that store's name to everyone.
- One player per stall, one stall per player, and only items from the chosen
  store can go on its tables and walls. To show a different store, give the
  stall up and claim it again.
- A player gives a stall up at its sign (**Give up stall**), or by leaving the
  game. Leaving has a two-minute grace period (`STALL_GRACE_MS` in
  `server.gd`), so a page reload or a dropped connection keeps the stall.
- When a stall is given up, everything in it is taken off display and goes back
  to the owner's inventory. How it was arranged is saved for next time (see
  below).

Each store remembers its own layout. When a stall is given up, or released
after the grace period, the position of every item in it is saved against the
store (table `stall_layout_item`, written by `releaseStall`). The next time the
player opens that store in a stall, any stall, the items go straight back to
the same tables and walls without a prompt, and the claim panel says how many
came back. An item that has since been deleted, sold out of the store, switched
between picture and model, or that no longer fits is skipped silently and stays
in the inventory. A player's three stores have three separate layouts. Nothing
is claimed automatically on joining: the player still chooses a stall and a
store. Updating an existing setup needs the migration
`20261210000000_stall_layouts` (`pnpm-s exec zen migrate deploy` from `web/`).

The backend decides all of this (`marketClaimStall`, `marketReleaseStall` and
`marketPlace` in `web/src/lib/market/procedures.ts`, table `stall_claim`). The
game server only checks that the player is standing at the sign, and asks the
backend to release the stalls of players who have been gone past the grace
period. Deleting a store on the website also frees its stall.

##### Display surfaces (tables and walls)

Items are placed on nodes in the `display_surface` group, each with
`metadata/surface_id` and `metadata/surface_kind` (`table` for 3D models,
`wall` for image frames). A stall names its own six surfaces when it loads,
from its number: `stall-3-table-left`, `stall-3-table-back`,
`stall-3-table-right`, `stall-3-wall-left`, `stall-3-wall-back` and
`stall-3-wall-right`. `validation.ts` builds the same list from `STALL_COUNT`.
Placements are saved relative to their surface, so you can move or rotate a
stall (or one of its tables or boards) in the editor and saved items follow it.

- **Don't scale surfaces.** The usable area is a fixed size (3.6 × 1.4 m for
  tables, 5.4 × 2.2 m on walls), set by `TABLE_*` / `WALL_*` in
  `game/scripts/store/market.gd` and the matching constants in `validation.ts`.
  A scaled surface logs a warning, and its usable area doesn't change. To
  resize, change those numbers in both files (and the table and board models).
- **Don't renumber stalls on a live server.** Saved placements and claims refer
  to stalls by number.

`godot --headless --path game res://tests/stall_smoke.tscn` checks the map
against these rules: stall numbers, surface names, that every table and wall
can be reached, the spawn points, and that `STALL_COUNT`, the world ID and the
protocol version are the same in the game and in `validation.ts`.

##### Mall models (Blender)

The mall's models are in `game/resources/models/mall/` as `.glb` files. They
were built in Blender by a script, in five colors (`PALETTE` in
`tools/mall/layout.py`): charcoal `#1E222A`, teal `#00A896`, coral `#FF4B4B`,
cream `#F4F1DE` and steel blue `#457B9D`.

- `tools/mall/mall_kit.blend` holds every model, for editing by hand in
  Blender. Export a changed model over its `.glb` (glTF binary, +Y up).
- `blender -b --factory-startup -P tools/mall/build_models.py` rebuilds all the
  models and `mall_kit.blend` from the measurements in `tools/mall/layout.py`.
  It overwrites edits made by hand in Blender.
- `python3 tools/mall/build_textures.py` draws the surface textures (needs
  only numpy).
- `python3 tools/mall/build_scenes.py` writes the mall, stall and prop scenes
  and the shared materials from the same measurements. It overwrites those
  scenes, so stop using it once you have arranged things in the Godot editor.

Collision shapes are in the scenes, not in the models. If you change a model's
shape, adjust the `CollisionShape3D` nodes of its scene to match.

##### Textures, lighting and graphics quality

The colors are still the five palette colors. Textures only add surface
detail on top: grout and glaze on the floor tiles, plaster on the walls,
grooved panels along the wainscot, carpet in the stalls, a ceiling grid, and
moving ripples on the fountain (`resources/shaders/water.gdshader`).

- The textures in `game/resources/textures/mall/` are drawn by
  `build_textures.py` from filtered random noise and a few measured shapes.
  Nothing is a photograph or comes from anywhere else, so there is nothing to
  license. Albedo textures are grayscale and only darken a material's palette
  color.
- The models carry plain-color materials. Each `.glb.import` file swaps them
  for the shared materials in `game/resources/materials/mall/` (written by
  `build_scenes.py` from `MATERIALS` and `DETAILS` in `layout.py`), so every
  model uses one copy of each texture. Texture coordinates are in meters; a
  material's `uv1_scale` says how many meters one repeat covers.
- Textures are imported lossless with mipmaps and with "detect 3D" turned off.
  Leave it off: the web build runs on phones and desktops alike, and no
  GPU-compressed format works on both.

The ceiling lights of the lobby, the concourse and each stall cast shadows
(group `mall_shadow`), including the shadows of players and of items on
display. The fountain's light swells and fades (`mall_pulse`) and the neon and
arcade lights stutter now and then (`mall_flicker`).
`game/scripts/world/mall_lighting.gd`, on the map's root node, runs all three.

**Graphics: High / Low** in the pause menu (`game/scripts/app/graphics.gd`,
saved in `user://settings.cfg`) switches the costly parts. High has shadows,
glow and 2× anti-aliasing. Low has none of them and draws the 3D view at 75%
of full resolution. Phones and tablets start on Low; everything else starts on
High. In a browser on Windows Low keeps full resolution: there the smaller view
is slower, because Chrome's Direct3D layer spends 3–4 ms a frame scaling it
back up (`Graphics.low_scale_pays`).

##### Draw calls

The renderer issues one draw call for every material of every model, and
another for every shadow-casting light that reaches it. As authored the mall
is 679 material slots for about 36,000 triangles, so on High the entrance view
took some 4,000 draw calls. When the map loads,
`game/scripts/world/static_batcher.gd` (called from `mall_lighting.gd`) merges
scenery that never moves, which brings that to about 2,100:

- Every node in the `batch_unit` group has all the models below it merged into
  one. Stalls are in the group (`build_scenes.py` puts them there). Add a new
  prop made of several models to the group in the same way.
- Materials that differ only in color become one material, with the color
  stored on the vertices. A new palette color on an existing surface costs no
  extra draw call; a new roughness, texture or glow does.
- Models under something the player can interact with are left alone, and so
  is anything scaled, see-through, or drawn with a shader. The scene files are
  not changed, so the editor shows the original models.
- A node in the `batch_region` group merges the units below it with each
  other as well: all the stalls, the mall's shell, the casino's shell, and the
  lobby's and concourse's furniture are each merged across the whole area
  (groups set in `build_scenes.py`). The renderer lights a model with at most
  `limits/opengl/max_lights_per_object` (16) lights, so a region is split
  along its length into as few stretches as keep every model within that;
  otherwise some lights would be dropped and parts of the mall would go dark.
  Don't put anything that moves in a region (the roulette wheel turns, so the
  casino room is not one).
- Neon tubes, light panels and screens are black and get all their colour
  from their glow, yet on High every shadow-casting light that reached one
  drew it again. They are drawn unlit instead, as bright as their glow
  (`StaticBatcher.unlit_glow`), plus `GLOW_SHEEN`, the faint highlight the
  lights gave them, so they look as they did.

On the development machine's GPU (Chrome), the regions and the unlit glow
together took the lobby view on High from 5.0 to 3.3 ms a frame and from 2,125
to 1,207 draw calls, the back of the casino from 5.4 to 3.6 ms, and the lobby on
Low from 1.8 to 1.5 ms. Merging takes about a tenth of a second at load in a browser.
`godot --headless --path game res://tests/batch_smoke.tscn` checks that the
merged scenery has the same triangles and colors in fewer draws.

Something that moves all the time must not cast a shadow. A light redraws its
whole shadow whenever a shadow caster within its range moves, so two things
made the lights draw their shadows again every frame on High:

- The turning roulette wheel, under the casino's ceiling light. The wheel and
  the ball cast no shadow now (`roulette_table.gd`; the wheel's is turned off
  after the merge, which leaves alone a model that casts no shadow).
- A body breathing while it stands idle. A body standing still now holds
  its pose wherever nobody can see it breathe (`PlayerAvatar._rest`): the
  player's own, which is never drawn but casts their shadow, and other
  players' off screen or more than `REST_DISTANCE` (10 m) away. It moves
  again, from the pose it held, as soon as the player moves or comes into
  sight. A body breathing in view nearby still makes the lights around it
  redraw, since that can be seen.

Standing still in the casino doorway on High, that is 164 draw calls a frame
where there were 733, and 1.5 ms where there were 2.3 on the development
machine's GPU (lobby: 2,125 from 3,036, 5.0 ms from 5.9). Walking still
redraws the shadows around the player, as it must. A card table's picture of
the cards and its chip stacks are not drawn while there is nothing on them,
and the baccarat table works out what it shows only while a round is on.

Posing a body (blending its animations and moving its bones) is most of what
another player costs each frame, and each new pose makes the lights around
it draw their shadows again. So a body that is further away, whose movement
is small on screen, is posed less often (`PlayerAvatar._process`): every
frame up to `NEAR_POSE` (6 m) from the camera, 30 times a second up to
`FAR_POSE` (14 m), and 15 times a second beyond that or off screen, where
only its shadow might show. Bodies are posed on different frames, and your
own is posed every frame. With 16 other players walking between 3 and 15 m
ahead, a frame takes about 1.3 ms less on Low in Chrome on the development
machine (3.4 to 2.1 ms in a typical view) and 0.5 to 0.8 ms less on High.

##### Browser download size

The Web preset in `game/export_presets.cfg` exports every resource except the
ones listed in its `exclude_filter`: the tests, the old demo map and its sky,
ground texture and test cube, and the three font styles nothing uses. That
keeps `index.pck` at 3.4 MB instead of 9 MB. If the game starts using one of
those files, take it off the list, or it will be missing in the browser only.

Two limits of the Compatibility renderer shaped this:

- A light that casts a shadow is drawn in a pass of its own and added to a
  picture that is already gamma-encoded, so it counts for far more than the
  same light without a shadow. `mall_lighting.gd` turns the shadow lights and
  the ambient light down on High (`SHADOW_ENERGY`, `SHADOW_AMBIENT`) by amounts
  measured to make High and Low equally bright. If you change a light's energy
  in the scene, compare the two settings again.
- Reflection probes together with shadow-casting lights drew streaks across
  floors and walls in testing, so the map has no probes. The floor's shine
  comes from the lights alone.

##### Text chat

Press **Enter** (or **T**) to type, **Enter** to send, **Esc** to cancel. A
message goes to everyone in the mall: it appears in the chat box in the corner
of each screen and as a speech bubble over the speaker's head for a few
seconds. Nothing is stored: a player who joins later does not see earlier
messages.

- Messages are at most 200 characters. The server cleans them (control and
  invisible characters, runs of spaces), masks words on a basic profanity list
  (`game/scripts/app/chat_filter.gd`), and limits each player to a burst of
  five messages, then one every two seconds.
- **Pause → Mute players** hides a player's messages on your screen only. The
  list shows everyone who has spoken since you joined.
- The game server relays chat itself (`game/scripts/app/chat.gd`); the web API
  is not involved.

##### Tokens

Tokens are play money. The first time a player enters the mall each day they
get 10 free tokens, and the counter in the top corner of the game shows what
they hold ("+10 tokens" appears when the day's tokens arrive). The day starts
at midnight US Eastern time (`America/New_York`, so it follows daylight saving
time). Unspent tokens carry over and there is no cap on the balance. Tokens
can't be bought, sold or cashed out, and a player can't hand them to another;
the casino (below) is the only other place they come from or go to. At its
poker table players do play each other, so there what one wins the others
lost.

- **Where they live:** `token_account` holds each player's balance and their
  lifetime total (everything they were given or won; spending never lowers
  it). `token_ledger` has one row per change (amount, reason, balance after,
  time) and is never edited. The code is `web/src/lib/tokens/procedures.ts`.
- **The daily grant** is decided by the web backend, never by the game client.
  The game server calls `POST /api/market/server/token-join` when a player's
  client has loaded the mall; the backend adds the tokens unless the ledger
  already has that player's grant for the Eastern day (a unique index on player
  + day, so joining twice at once still grants once), and the game server tells
  the client its balance. A player who stays in the mall past midnight gets
  the new day's tokens the next time they join.
- **Spending and winning (for games on the game server):**
  `Tokens.debit(peer_id, amount, "casino_bet", request_id)` and
  `Tokens.credit(user_id, amount, "casino_win", request_id)` in
  `game/scripts/app/tokens.gd`. Both return `{"ok": ...}` with the new balance
  and tell the player's client. A debit fails with `INSUFFICIENT_TOKENS` rather
  than take a balance below zero. Repeating a call with the same `request_id`
  changes the balance once, so a call that timed out can be retried safely.
  They use `/api/market/server/token-debit` and `token-credit`, which like
  every `/api/market/server/*` call need `GAME_SERVER_SECRET`. The allowed
  reasons are listed at the top of `procedures.ts`.
- **Bets are remembered until they are settled.** A debit that names a round
  (`Tokens.debit(..., round_id)`) also records an open bet in `casino_bet`, in
  the same transaction that takes the tokens. The bet stays open until the
  game server pays a win on that round (`Tokens.credit(..., round_id)`), closes
  the round as lost (`Tokens.close_round`), calls off one bet
  (`Tokens.void_bet`) or refunds the round (`Tokens.refund_round`). A refund
  gives the stake back with the reason `casino_refund` and adds nothing to the
  lifetime total; a refund credit that claims an earned amount is refused
  (`INVALID_AMOUNT`). A win on a round with no open bet of that player's is
  refused (`BET_NOT_OPEN`), so a round can't be both refunded and paid. A bet
  called off before its debit reached the backend is remembered for a day, and
  the late debit is refused (`BET_VOIDED`), so it can't be taken afterwards. The
  calls are `/api/market/server/casino-void`, `casino-close` and
  `casino-refund`.
- **Winnings and the lifetime total:** casino winnings count towards a
  player's lifetime total up to 20 tokens per player per day (the same US
  Eastern day as the daily grant, so the allowance resets at midnight in New
  York). Past that, a win is still paid to the balance in full; it only adds
  nothing more to the lifetime total until the next day. A win that straddles
  the limit counts in part. The daily grant always counts in full and uses
  none of the allowance, and refunds count for nothing either way. The
  backend applies the limit when it records a `casino_win`
  (`CASINO_DAILY_EARN_CAP` in `web/src/lib/tokens/procedures.ts`), whatever
  the game server asked to have counted.
- **On the website,** `getTokenSummary(userId)` in
  `web/src/lib/tokens/summary.ts` returns the balance and lifetime total for
  server-rendered pages.

```sh
# Web: needs a disposable Postgres server on a 554xx port (the test creates
# and drops its own database there).
cd web && DATABASE_URL="postgresql://postgres@127.0.0.1:55432/postgres?schema=public" pnpm test:tokens
# Game: the counter, the notice and the server calls during a backend outage.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/tokens_smoke.tscn
```

##### Casino

Behind the lobby's entrance doors (under the EXIT sign, with CASINO in neon
above it; a player spawns with their back to them) is a casino with eight
slot machines along the side walls, one roulette table in the middle, and
beyond it, by the back wall, three card tables: blackjack on the left, poker
in the middle under the neon sign, and baccarat on the right. Walk up to a
machine or a table and use it (E, or the USE button on a phone) to play.
Everything is played for tokens, and the game server decides every
result (`game/scripts/casino/casino.gd`, and `baccarat_game.gd`,
`blackjack_game.gd` and `poker_game.gd` beside it); a client only asks to
spin, to bet or for a card. Results come from the operating system's
cryptographic random source (`casino_rng.gd`).

A slot machine and the roulette table open a panel in the middle of the
screen. **The card tables are played looking at the table**: using one moves
the camera to a seat over the cloth (`table_view.gd`), where the cards and
the chips are, and puts the game's prompt at the right-hand side of the
screen, clear of the table. The prompt has what is chosen before a hand (the
bet, the chips) and the rules; what is done during one is done on the table,
with buttons that lie on the cloth (`table_button.gd`), pressed with the
pointer or a finger: HIT, STAND, DOUBLE, SPLIT and DEAL at blackjack; the
three bets painted on the baccarat table; FOLD, CHECK or CALL, and BET or
RAISE on the rail of the poker table. A button that can't be pressed now is
dark. Close the prompt (or press Escape) to get up, which gives the camera
back. Only the player sees their own buttons; the cards and chips on the
cloth are there for everyone in the room.

**Slot machines** (`slots.gd`): one player at a time per machine, a bet of 1,
2, 5 or 10 tokens a spin. Three reels of 20 symbols each; the three symbols
on the line pay, as a multiple of the bet (what comes back in all, so 1 is the
stake returned):

| Line | Pays |
| --- | --- |
| Three Sevens | 50 |
| Three Tokens | 25 |
| Three Stars | 15 |
| Three Diamonds | 10 |
| Three Bars | 5 |
| Three Cherries | 5 |
| Two Cherries, anywhere | 3 |
| One Cherry, on the first reel | 1 |

Over the 8,000 possible spins that pays back 7,600 for every 8,000 bet: a
return to the player of exactly 95% (a 5% house edge), with about one spin in
three (33.5%) paying something. The reels and the pays are the constants at
the top of `slots.gd`; the test below adds up every possible spin, so if you
change either it tells you what the return has become.

**Roulette** (`roulette.gd`): one table for everyone, European rules with a
single zero. Bets: a single number (pays 35 to 1), red or black, odd or even,
1-18 or 19-36 (1 to 1), a dozen or a column (2 to 1). Zero wins only for a bet
on 0. Every bet returns 36/37 on average, a house edge of 2.7%. A bet is 1 to
10 tokens on one spot, at most 50 tokens a player a round. Chips can be taken
off again while the table is taking bets (see Chips below). The round goes:

1. **Place your bets.** The table waits; the wheel doesn't spin for nobody.
   The first bet starts a 25-second countdown, shown on the board over the
   table and in the panel. (The board casts no shadow, so the cloth under it
   is evenly lit: it is a part of its own in the model, `RouletteBoard`, and
   `roulette_table.gd` turns its shadow off.)
2. **No more bets** (3 seconds). Bets whose tokens are still being taken are
   finished off; nothing new is accepted.
3. **The wheel spins** (9 seconds). The result is already drawn on the
   server; clients are sent it to land the ball on, and everyone near sees
   the same spin.
4. **Result** (7 seconds). Winners are paid, and each player who bet is told
   what they staked and got back, in the panel and in the chat box. Then the
   table clears for the next round.

Everyone's chips show on the table, and the last ten numbers are listed in
the panel. The wheel's pockets are numbered and coloured as the layout on the
cloth is: coral for red, charcoal for black, teal for zero
(`tests/wheel_smoke.tscn` checks the model). The lengths are
`bet_ms`, `closed_ms`, `spin_ms` and `result_ms` in `casino.gd`; the limits are
`MIN_BET`, `MAX_BET` and `MAX_ROUND` in `roulette.gd`.

**Chips.** A token on a table is a chip (`chip.glb`, built by
`build_models.py`; its size is `CHIP_RADIUS` and `CHIP_HEIGHT` in
`layout.py`): one chip for each token, ten to a pile, with the next pile
started beside it, so a bet can be counted by looking at it
(`chip_stacks.gd`). On the roulette and baccarat tables a player's own chips
are cream and everyone else's are teal; other players' chips stop at three
piles a bet, however much is there. At blackjack a player sees only their
own. At poker everyone's chips are on the table: each player's in the ring at
their place, their bet in front of it, and the pot, in coral, in the middle.

At roulette and baccarat, chips can be taken off again for as long as the
table is taking bets: choose **Remove** in the panel (roulette) or the prompt
(baccarat) in place of a chip, then
tap the bet. Each tap takes off the last chip put there (a 5 chip comes off as
5), and its tokens come back at once. When a round's last chip comes off, the
countdown stops and the table waits again. Once the bets close, what is on
the table stays. At blackjack there is nothing to take back: the bet is made
when the cards are dealt. At poker a bet stays in the pot, and a player takes
the chips they have left when they get up.

**Cards.** Baccarat and blackjack deal every card afresh from all 52
(`cards.gd`), as if from a shoe that never runs down, so counting cards
tells a player nothing and the returns below are exact. At poker no card can
be dealt twice, so each hand there is dealt from a freshly shuffled pack of
52.

**Baccarat** (`baccarat.gd`, run by `baccarat_game.gd`): one table for
everyone, played as punto banco. Two hands are dealt, the Player's and the
Banker's, and players bet on which ends nearer to 9, or on a tie. Aces count
1, tens and pictures nothing, and only the last digit of a hand's total
counts. Nobody chooses anything after betting: whether each hand takes a
third card is fixed by the usual drawing rules (at the top of `baccarat.gd`).

| Bet | Pays | Returns on average |
| --- | --- | --- |
| Player | 1 to 1 | 98.77% |
| Banker | 1 to 1, but only the bet back when the Banker wins with three cards making 7 | 98.98% |
| Tie | 8 to 1 | 85.88% |

When the hands tie, bets on Player and Banker are returned. There is no 5%
commission on Banker wins (tokens are whole numbers); the three-card 7 that
only returns the bet takes its place. A bet is 1 to 10 tokens on each of the
three, and can be taken off again until the bets close. The round goes like
roulette's:
the table waits for a first bet, which starts a 20-second countdown; no more
bets (3 seconds); the cards are turned over one at a time (7 seconds), on the
cloth, already drawn on the server; then the result (7 seconds), when winners
are paid and told in the prompt and the chat box. The board hanging over the
table says BACCARAT, and under that how the round stands: "Place your bets",
the countdown, "No more bets", then who won. Everyone's chips show on the
three boxes on the cloth, which are pressed to bet on them, and the last
twelve results are listed in the prompt. The lengths are `bet_ms`, `closed_ms`,
`deal_ms` and `result_ms` in `baccarat_game.gd`; the limits and the tie's pay
are `MIN_BET`, `MAX_BET` and `TIE_RETURNS` in `baccarat.gd`.

**Blackjack** (`blackjack.gd`, run by `blackjack_game.gd`): each player plays
their own hand against the dealer, at their own pace, so nobody waits for
anybody else. A bet is 2, 4, 6 or 10 tokens (even, so that a blackjack pays a
whole number). The rules:

- A blackjack (an ace and a ten-card dealt) pays 3 to 2; a hand that beats
  the dealer's pays 1 to 1; the same total returns the bet.
- The dealer stands on every 17, and looks at the face-down card when showing
  an ace or a ten-card: a dealer's blackjack ends the hand there.
- Hit, stand, or double on the first two cards of a hand (as much again, one
  card, and stand).
- Two cards that count the same can be split once, for as much again. Split
  aces get one card each; 21 on a split hand pays 1 to 1; a split hand can be
  doubled.
- No insurance and no surrender. A hand that reaches 21 stands by itself.

Played as well as it can be, that returns 99.43% (a house edge of 0.57%). A
player has 40 seconds for each move (`turn_ms` in `blackjack_game.gd`), shown
in the prompt; one who does nothing, walks off or leaves the mall stands when
the time is up, so every hand ends and is paid. (A double or a split that is
refused, for want of tokens say, gives no time back.) A player sees their own cards
on the cloth; other players' hands are not shown. The dealer's face-down card
is not sent to the client until the hand is over.

**Poker** (`poker.gd`; `poker_round.gd` plays a hand and `poker_game.gd`
runs the table): limit Texas hold'em between the players sitting at the
table, as in a casino's card room. The table seats five. This is the one game
where players play each other and not the house, so the chips one player wins
are chips the others lost.

- **Sitting down.** Using the table seats a player to watch. To play, pick
  10, 20 or 40 chips in the prompt and sit down: a chip costs a token. More
  can be bought between hands, while a player has fewer than 40. A new player
  is dealt in from the next hand.
- **A hand.** The dealer button moves on one player each hand. The player
  after it puts in the small blind (1) and the next the big blind (2); with
  two players the button has the small blind. Everyone is dealt two cards of
  their own, then five are turned up on the table: three (the flop), one (the
  turn) and one (the river), with a round of betting before the flop and
  after each. Whoever is left makes the best five cards from their own two
  and the table's five, and the best hand takes the pot; equal hands share
  it, and a chip that can't be shared goes to the first of them after the
  button. A player who is the only one left takes the pot without showing.
- **Betting.** On their turn a player folds, checks or calls, or bets or
  raises. A bet or raise is a fixed amount: 2 before the flop and on it, 4 on
  the turn and the river, and at most four of them in a betting round (the
  big blind counts as the first). A bet nobody calls goes back to whoever
  made it.
- **All in.** A player without the chips to call puts in what they have and
  plays for the part of the pot they matched; the rest is a side pot between
  the players who put in more.
- **The rake.** The house keeps 1 chip of every 20 in a pot that saw the
  flop, 3 at most. A pot won before the flop is not raked.
- **Time.** A player has 30 seconds for a move (`turn_ms`), shown in the
  prompt. One who lets it run out checks if they can and folds if they can't,
  so a hand always ends; twice running (`idle_limit`) and they are stood up
  at the end of the hand. A move sent for a turn whose time has run out is
  refused, not taken for the next one. A finished hand stays on the table for 6 seconds
  (`pause_ms`), with the cards that were shown and who won what, and then
  the next is dealt.
- **Getting up.** Pressing "Stand up", closing the prompt, walking away from
  the table or leaving the mall gets a player up: a hand they are in is
  folded, and they are paid a token for every chip they have left. A player
  who is all in has nothing left to decide, so their hand is played out
  instead, and they are up, with what it won, when it is over. A player out
  of chips is stood up and can buy in again. The pause menu (Escape) closes the prompt but
  keeps the seat, so a key press does not fold a hand: turns missed while
  paused are checked or folded as for anyone who does not move, and walking
  back up to the table opens the prompt with the seat as it was.
- **The house's player.** One player alone at the table is joined by the
  house's own player, "House" (`poker_house.gd`), so there is always a game;
  it gets up when a second player sits down. It sees only what a player in
  its seat would: its own two cards and the table. It plays with the house's
  chips, so what it loses to a player is new tokens and what it wins is gone,
  as at the other games. **It is not a strong player.** It judges its hand by
  dealing out the rest of the cards a hundred times, bets and calls on that,
  and bluffs now and then; a good player will beat it over time, rake and
  all, so unlike the other games this one has no fixed house edge when
  played against the house. Set `house_sits` to false in `poker_game.gd` to
  have a player alone wait for a second one instead.

Every player at the table sees their own seat in the middle of the curve,
nearest to them, with their own cards face up; the other players keep their
order round the table, and their cards are face down until a showdown. A
card that is face down is never sent to a client it doesn't belong to, and
the cards still to come are never sent to anyone. The stakes, the cap, the
buy-ins and the rake are the constants at the top of `poker.gd`.

On the backend a player's chips are one open bet, like any other bet in the
casino. Nothing is asked of the backend during a hand. When a hand ends,
each player whose chips changed is paid for the chips they now have and buys
the same chips again, so the backend always holds exactly what each player
at the table has as of the last finished hand; the next hand waits until that
is done. Winnings count towards a player's lifetime total only as far as they
take the player's poker for the day (tokens paid for chips, less tokens paid
for them) past its best so far, so chips passed back and forth between
friends count once at most. The game server keeps that count in memory
(`poker_tally.gd`), so it starts again when the server does.

**How the money is kept safe:**

- A bet's tokens are taken before the bet counts. If the player can't afford
  it, the bet is refused with a message and nothing is taken.
- Winnings are paid when the result is in, to the player's account, so a
  player who has left the mall or lost their connection is paid all the same.
- Every bet and every payment has its own ID, and the backend applies each ID
  once per player. A request repeated after a lost reply can't take or pay
  twice.
- The backend remembers each bet as open until it is settled (see Tokens
  above). **If the game server stops in the middle of a round** (a deploy, a
  crash, the machine going down), the round is not played out: when the game
  server next starts, it refunds every bet still open before it takes a new
  one ("Casino: refunded N bet(s) left open by the last run" in its log); for
  a blackjack hand that is the first bet and any double or split on it. At
  the poker table every player gets back the chips they had after the last
  hand that finished: the hand that was being played doesn't count. The
  game server keeps nothing on disk, and nothing is lost if it is killed
  without warning. This assumes one game server per database, which is how
  the deployment runs.
- If the backend can't be reached when a bet is placed, the bet is refused;
  had the tokens been taken after all, they are returned 15 seconds later.
  If it can't be reached when a win is due, the game server keeps trying
  until the win is paid. At the poker table a player whose chips can't be put
  back on the backend after a hand is paid for them and stood up, so nobody
  plays with chips the backend doesn't hold.
- Chips taken back leave the table at once, and the backend is asked to call
  that one bet off; the round is not settled, and nobody on it is paid,
  until it has, so a bet that was taken back is never played and never
  lost. If the backend can't be reached it is asked again in the background
  and the player is told the tokens are on their way; the wheel and the deal
  go on without it, so one player's take-back never holds up the table. If
  the backend refuses, it still holds the bet, so the chips go back on it
  and the player is told they couldn't be taken back. That holds even when
  the refusal only comes from the background retry, after the player was
  told the tokens were on their way: the bet goes back in its round, which
  is settled only after the retry has its answer, and a line in the chat box
  tells the player it stays in the round. Until the backend has answered,
  chips on their way back still count against the bet and round limits, so
  a bet put down in their place can't take a spot past its limit if they
  go back on.
- Every message from a client is checked on the server: whole numbers only,
  the bet sizes above, a player standing at the machine or the table, bets
  only while the table is taking them, at blackjack and poker only the moves
  the hand allows and at poker only on the player's own turn, and at most a
  burst of 12 requests, then one every 0.4 seconds. What the server tells a
  client is checked too before it is shown (`checked_state` in
  `poker_game.gd`).
- Only what a player wins on top of their stake counts towards their lifetime
  total, and that up to the daily limit described under Tokens.

**Changing the room.** The casino is part of `retro_mall.tscn` (the `Casino`
node), built like the rest of the mall from `tools/mall/layout.py` by the
Blender and scene scripts (see Mall models). Slot machines are instances of
`scenes/objects/casino/slot_machine.tscn`, each with its own `number`; add
another by adding an instance with the next number. There must be exactly one
`roulette_table.tscn`, one `baccarat_table.tscn`, one `blackjack_table.tscn`
and one `poker_table.tscn`: each game is one table for the whole mall. Where
the card tables stand, their size, and where the cards and the chips lie on
the cloth are `BACCARAT_*`, `BLACKJACK_*`, `POKER_*` and `CARD_*` in
`layout.py` (the poker table's five places are `POKER_SEATS`, angles round
the curve, at `POKER_SEAT_RADIUS`, and its pot is `POKER_POT`). Where a
seated player's camera is and where the buttons lie are constants at the top
of each table's script (`EYE`, `LOOK` and the button positions in
`blackjack_table.gd`, `baccarat_table.gd` and `poker_table.gd`). The symbols
on the reels are `resources/textures/mall/slot_symbols.png`, drawn by
`build_textures.py`; the playing cards are drawn in code (`card_art.gd`) and
laid on the cloth (`card_felt.gd`).

```sh
# The rules, the payouts, a whole round, refunds and outages, with a stand-in
# for the backend.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/casino_smoke.tscn
# The same for baccarat and blackjack. It deals every possible baccarat round
# and works out the best play at blackjack, so if you change a rule or a
# payout it tells you what the return has become.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/cards_smoke.tscn
# Taking chips back at roulette and baccarat: what comes off, when it can't,
# and that a bet taken back is never played or lost, outages included.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/takeback_smoke.tscn
# The card tables on screen: the camera goes to the table and comes back,
# every button on the cloth is on screen, clear of the prompt and pressed by
# a click on it, and the boards over the tables. Headless it presses by
# touch; on a display it uses the pointer the game draws.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/tables_smoke.tscn
# Poker's rules: the ranking of every five-card hand, hands played move by
# move (blinds, the cap, all-ins and side pots, split pots), 1,500 hands
# played at random with every chip accounted for, and the house's player.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/poker_smoke.tscn
# Poker's table on the game server, with a stand-in for the backend: sitting
# down and getting up, who is told what, the clock, the house's player,
# outages, 200 hands with every token accounted for, and what a stopped
# server refunds.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/holdem_smoke.tscn
```

`tests/native_smoke.tscn` with `TEST_CASINO=play` plays a spin and a round
of roulette against a real backend and game server, as a signed-in player,
taking one bet back on the way; `TEST_CASINO=cards` plays three hands of
blackjack, two of poker against the house's player and a round of baccarat
the same way, with the buttons on the tables (those steps are in
`tests/native_cards.gd`).

##### Phones and tablets

On a phone or tablet the game uses on-screen controls (`game/scripts/app/touch_controls.gd`): a thumbstick on the
left to walk, drag anywhere on the right to look, and buttons for jump, duck,
run, use, the bag (inventory), chat, pause and full screen. While placing an
item there are Place, Turn and Cancel buttons. Computers never show them, even
with a touchscreen: the game decides once at start-up (`InputMode.handheld()`),
from the browser's Android or iOS platform or, for iPads that report themselves
as Macs, from the main pointer being a finger.

- **Full screen:** the full-screen button uses the browser's own full-screen
  mode and locks the screen to landscape where the browser allows it (Android).
  Safari on iPhone has no full-screen mode for web pages; there, use **Share →
  Add to Home Screen** and start the game from the new icon, which opens it
  without the browser's bars (`web/public/game.webmanifest` and the tags in
  the export's `html/head_include`).
- Holding the phone upright shows a "turn your phone sideways" message.
- Looking around follows each finger's position, not the `relative` of its
  drag events: in a browser Godot 4.7 measures `relative` against whichever
  finger the browser listed in the same place last time, so with a thumb on
  the stick it can be the distance between the two fingers.
  `game/tests/touch_fingers_smoke.tscn` feeds the controls two fingers the way
  a browser reports them.
- Typing (chat, search boxes) opens a normal HTML text box over the game, so
  the phone's keyboard, autocorrect and paste work.

`THRIFT_TOUCH=1` in the environment starts a desktop build with the touch
controls on, for testing.

##### Signing in inside the game

The web build shows its sign-in screen as a real HTML form over the game
(`game/scripts/app/web_login.gd`) instead of text boxes drawn by the game, so
browsers and password managers can fill in the email and password and offer to
save them. The form only appears when there is no website session (after
signing out in the game, or when the session has expired), because the game
page itself requires one. Desktop builds keep the built-in form.

##### Game/API version check

The game and the web API share a protocol version, so a browser tab still
running an old game build can't misread data after a deploy. It is defined in
two places, which must match:

- `GAME_PROTOCOL` in `web/src/lib/market/validation.ts`
- `PROTOCOL` in `game/scripts/app/api.gd`

The game sends it in an `X-Thrift-Protocol` header. The API checks it when the
game joins the world (`/api/market/ticket`) and reads it (`/api/market/world`).
On a mismatch it returns `426` and the game shows an "Update required" screen
with a Reload button. The dedicated game server sends the same header, and every
`/api/market/server/*` call checks it too, so an old game server stops working
rather than serving data in the old format.

Bump both numbers in the same change whenever a deploy changes what the game
sends or how it reads responses (for example, version 2 moved placements to
surface-local coordinates, version 3 added the mall's stalls and claims,
version 4 added text chat, version 5 changed how the game server tells
clients where players are, version 6 added tokens, version 7 added the
casino, version 8 added its card tables and taking chips back, and version 9
made the game server announce a world change by its revision number instead of
sending each player the whole world; each player then fetches
`/api/market/world` itself).
Deploy the web app and the dedicated game server together: the old game server
can't reach the API once the web app is updated, and restarting it is what
disconnects open tabs so they see the reload message.
