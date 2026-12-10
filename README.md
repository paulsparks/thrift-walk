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
and finished models are stored in `SCAN_STORAGE_DIR` (see `secretspec.toml`). It
defaults to `storage/scans` in the repository (ignored by git), so scans
survive a restart of the services or of the machine. A relative path starts at
the repository root for both the web app and the worker; production uses an
absolute path. Don't point it at `/tmp`: that is cleared on restart, and the
scanned items in players' inventories would be left without their models. The
MASt3R model weights download from Hugging Face on first use.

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
photos into a 1024×1024 base-color texture embedded in the GLB (as JPEG), using
dense surface colors for regions without a reliable photo view.
The worker uses Blender (included in `devenv`, or set `BLENDER_BIN`) to render
an 800×800 transparent PNG after reconstruction, before marking the scan complete.
Each scan stores `<id>/model.glb` and `<id>/preview.png`. The PNG is used in the
store, scan picker, profile, and game inventory/details. To backfill an existing
model without rerunning reconstruction, run from `worker/`:
`python -c 'from pathlib import Path; from preview import generate_preview; generate_preview(Path("/path/to/scan/model.glb"))'`.

Regression checks: the `test:market` script requires `DATABASE_URL` to point
to a disposable PostgreSQL service on port 55432. The model/interaction and
mall/stall, chat, touch-control, scenery-merging, movement-snapshot and
casino smoke tests run without a backend:
`godot --headless --path game res://tests/scan_model_smoke.tscn`,
`godot --headless --path game res://tests/stall_smoke.tscn`,
`godot --headless --path game res://tests/chat_smoke.tscn`,
`godot --headless --path game res://tests/touch_smoke.tscn`,
`godot --headless --path game res://tests/touch_fingers_smoke.tscn`,
`godot --headless --path game res://tests/batch_smoke.tscn`,
`godot --headless --path game res://tests/snapshot_smoke.tscn` and
`godot --headless --path game res://tests/casino_smoke.tscn`.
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

Merging takes about a tenth of a second at load in a browser.
`godot --headless --path game res://tests/batch_smoke.tscn` checks that the
merged scenery has the same triangles and colors in fewer draws.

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
can't be bought, sold, cashed out or given to another player; the casino
(below) is the only other place they come from or go to.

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
  lifetime total. A win on a round with no open bet of that player's is
  refused (`BET_NOT_OPEN`), so a round can't be both refunded and paid. The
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
slot machines along the side walls and one roulette table in the middle.
Walk up to a machine or the table and use it (E, or the USE button on a
phone) to open its panel. Everything is played for tokens, and the game
server decides every result (`game/scripts/casino/casino.gd`); a client only
asks to spin or to bet. Results come from the operating system's
cryptographic random source (`casino_rng.gd`).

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
10 tokens on one spot, at most 50 tokens a player a round, and can't be taken
back once placed. The round goes:

1. **Place your bets.** The table waits; the wheel doesn't spin for nobody.
   The first bet starts a 25-second countdown, shown on the board over the
   table and in the panel.
2. **No more bets** (3 seconds). Bets whose tokens are still being taken are
   finished off; nothing new is accepted.
3. **The wheel spins** (9 seconds). The result is already drawn on the
   server; clients are sent it to land the ball on, and everyone near sees
   the same spin.
4. **Result** (7 seconds). Winners are paid, and each player who bet is told
   what they staked and got back, in the panel and in the chat box. Then the
   table clears for the next round.

Everyone's chips show on the table (a player's own in cream, the others' in
teal), and the last ten numbers are listed in the panel. The lengths are
`bet_ms`, `closed_ms`, `spin_ms` and `result_ms` in `casino.gd`; the limits are
`MIN_BET`, `MAX_BET` and `MAX_ROUND` in `roulette.gd`.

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
  one ("Casino: refunded N bet(s) left open by the last run" in its log). The
  game server keeps nothing on disk, and nothing is lost if it is killed
  without warning. This assumes one game server per database, which is how
  the deployment runs.
- If the backend can't be reached when a bet is placed, the bet is refused;
  had the tokens been taken after all, they are returned 15 seconds later.
  If it can't be reached when a win is due, the game server keeps trying
  until the win is paid.
- Every message from a client is checked on the server: whole numbers only,
  the bet sizes above, a player standing at the machine or the table, bets
  only while the table is taking them, and at most a burst of 12 requests,
  then one every 0.4 seconds.
- Only what a player wins on top of their stake counts towards their lifetime
  total, and that up to the daily limit described under Tokens.

**Changing the room.** The casino is part of `retro_mall.tscn` (the `Casino`
node), built like the rest of the mall from `tools/mall/layout.py` by the
Blender and scene scripts (see Mall models). Slot machines are instances of
`scenes/objects/casino/slot_machine.tscn`, each with its own `number`; add
another by adding an instance with the next number. There must be exactly one
`roulette_table.tscn`. The symbols on the reels are
`resources/textures/mall/slot_symbols.png`, drawn by `build_textures.py`.

```sh
# The rules, the payouts, a whole round, refunds and outages, with a stand-in
# for the backend.
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/casino_smoke.tscn
```

`tests/native_smoke.tscn` with `TEST_CASINO=play` plays a spin and a round
against a real backend and game server, as a signed-in player.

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
clients where players are, version 6 added tokens, and version 7 added the
casino).
Deploy the web app and the dedicated game server together: the old game server
can't reach the API once the web app is updated, and restarting it is what
disconnects open tabs so they see the reload message.
