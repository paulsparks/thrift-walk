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

After signing in, users enter a six-digit approval code to unlock their account.
Approved admins can generate, copy, and delete unused codes in **Profile → Approval Codes**. Codes stay valid until
redeemed, and each code approves one account. The approval migration enables
existing admins. On a fresh database, sign up first, then have the database
operator set that specific account’s role to Admin and its approved flag to true.

#### Worker (3D scanning)

Uploaded item photos are turned into `.glb` models by a Python worker in
`worker/` (MASt3R for reconstruction, Open3D for cleanup and meshing). The web
app queues local development jobs in Redis. The Runpod deployment uses PostgreSQL instead. A CUDA GPU is strongly
recommended; MASt3R on CPU takes minutes per scan. On WSL 2 the GPU comes from
the Windows NVIDIA driver, so no Linux driver install is needed.

One-time setup, from the repo root inside `devenv shell`:

```bash
# MASt3R (and its DUSt3R submodule), pinned as a git submodule.
git submodule update --init --recursive
# If your checkout has no worker/mast3r gitlink, install the worker image's pinned revision:
if [ ! -f worker/mast3r/requirements.txt ]; then
  git clone https://github.com/naver/mast3r.git worker/mast3r
  git -C worker/mast3r checkout f5209afc300cec36239a7ac992263f36847bbba0
  git -C worker/mast3r submodule update --init --recursive
fi

# PyTorch first. Pick the build that matches your CUDA version from
# https://pytorch.org/get-started/locally/ (cu128 shown here).
pip install torch torchvision --index-url https://download.pytorch.org/whl/cu128

pip install -r worker/mast3r/requirements.txt
pip install -r worker/mast3r/dust3r/requirements.txt
pip install -r worker/requirements.txt
```

Then, with `devenv up -d` running, start the worker with `worker-s`. Scan photos
and finished models are stored in `SCAN_STORAGE_DIR` (see `secretspec.toml`); it
defaults to a folder under `/tmp`, which may be cleared on restart, so point it
somewhere permanent to keep your scans. The MASt3R model weights download from
Hugging Face on first use.

Model size and smoothness can be tuned with environment variables when starting
the worker, for example `SCAN_TARGET_TRIANGLES=2000 worker-s`:

- `SCAN_TARGET_TRIANGLES`: simplification target (default 6000; tiny hole repairs can add a few triangles)
- `SCAN_SMOOTHING`: surface smoothing before simplification (default 10, 0 = off)
- `SCAN_VERTEX_SMOOTHING`: final smoothing of the low-poly mesh (default 2, 0 = off)
- `SCAN_POISSON_THREADS`: CPU threads for Poisson reconstruction (default 8, minimum 1)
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
Support-plane bottom closure is restored to keep compact objects from losing
flat bases. This can bridge open footprints such as wheeled objects. Hole repairs
cover small boundaries up to 5% of the object diagonal, plus nonplanar corner
boundaries up to 20%. Larger and medium planar openings remain unfilled.
`SCAN_DEPTH_CARVING=1` enables experimental depth-based surface deletion; it is
off by default after visible fragmentation in real scans. Photo projection uses
batched mesh ray visibility instead of learned depth/confidence cutouts during
texture baking, with smooth normals and CUDA photo sampling. The ray queries
run on CPU and are timed as `texture_mesh_visibility`. Standalone projection
without a mesh retains the depth/confidence fallback. Occlusion checks remain;
this does not remove lighting already present in photos or recover missing depth
detail. Twenty-photo scans compare 190 pairs and take longer than small sets.
Rebuild/redeploy the worker image
to apply code changes; deployment CPU/GPU capacity is not changed by these knobs.

Note that MASt3R's code and weights are released for non-commercial use.

Python code in `worker/` is formatted and linted with [ruff](https://docs.astral.sh/ruff/)
(configured in `worker/ruff.toml`; MASt3R is excluded). It's included in the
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
on its walls. While placing a model, scroll the mouse wheel to rotate it in
15° steps, then click to place. Models retain their proportions. Changing media type returns
an already-placed item to inventory so it can be placed on the correct surface. A scan attached to an item cannot be deleted until
the item is changed or removed.

Apply the database migration from `web/` with `pnpm-s exec zen migrate deploy`
and rebuild the browser/dedicated game exports when updating an existing setup.
The web server and worker must share `SCAN_STORAGE_DIR`: listed models are
served from there; unattached scans remain private.

The worker UV-unwraps the simplified mesh with Blender and projects the original
photos into a 1024×1024 base-color texture embedded in the GLB, using dense
surface colors for regions without a reliable photo view.
The worker uses Blender (included in `devenv`, or set `BLENDER_BIN`) to render
an 800×800 transparent PNG after reconstruction, before marking the scan complete.
Each scan stores `<id>/model.glb` and `<id>/preview.png`. The PNG is used in the
store, scan picker, profile, and game inventory/details. To backfill an existing
model without rerunning reconstruction, run from `worker/`:
`python -c 'from pathlib import Path; from preview import generate_preview; generate_preview(Path("/path/to/scan/model.glb"))'`.

Regression checks: the `test:market` script requires `DATABASE_URL` to point
to a disposable PostgreSQL service on port 55432. The model/interaction and
mall/stall smoke tests run without a backend:
`godot --headless --path game res://tests/scan_model_smoke.tscn` and
`godot --headless --path game res://tests/stall_smoke.tscn`.

#### Game

Development for the Game will take place in **Godot 4.7**.

Make sure to use Visual Studio Code as your editor:

- Editor > Editor Settings > Text Editor > External
- Exec Path: (Your VSCode executable path)
- Exec Flags: {project} --goto {file}:{line}:{col}
- Use External Editor: On

##### The mall (`retro_mall.tscn`)

The game world is `game/scenes/maps/retro_mall.tscn`: a lobby where players
spawn, and a concourse with ten stalls, five on each side. The dedicated server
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
  to the owner's inventory.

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
- `python3 tools/mall/build_scenes.py` writes the mall, stall and prop scenes
  from the same measurements. It overwrites those scenes, so stop using it once
  you have arranged things in the Godot editor.

Collision shapes are in the scenes, not in the models. If you change a model's
shape, adjust the `CollisionShape3D` nodes of its scene to match.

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
surface-local coordinates, and version 3 added the mall's stalls and claims).
Deploy the web app and the dedicated game server together: the old game server
can't reach the API once the web app is updated, and restarting it is what
disconnects open tabs so they see the reload message.
