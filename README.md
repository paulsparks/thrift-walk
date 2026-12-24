# Thrift Walk

A browser mall game (Godot, `game/`), its website and API (Next.js, `web/`) and
a worker that turns item photos into 3D models (Python, `worker/`).

## Ubuntu deployment with Docker Compose

Follow the [Ubuntu deployment guide](deploy/README.md) for first install,
upgrades, first-admin setup, backups and restore. For 3D scans, enable the
[Runpod overlay](deploy/runpod/README.md) before starting the app: the server
runs only a CPU dispatcher, and reconstruction runs on the GPU endpoint. Back up
PostgreSQL, image storage, scan storage and the private env file together.

## Getting Started with Development

### Prerequisites

- Linux or [WSL 2](https://learn.microsoft.com/en-us/windows/wsl/about)
- [Nix Package Manager](https://nixos.org/download/)
- [Devenv](https://devenv.sh/getting-started/)
- The recommended VSCode extensions (`./.vscode/extensions.json`), for
  formatting, linting, TypeScript and Godot integration

Then run `devenv shell`, or [enable auto activation](https://devenv.sh/auto-activation/).

## Web

1. Start the background services (Postgres, Redis) with `devenv up -d`. Stop them
   with `devenv processes down`.
2. Configure secrets once: run `secretspec config init` and select `env`, then the
   `development` profile. Then run `secretspec config provider add env "env://"`
   and `secretspec config provider add dotenv "dotenv://"`.
3. From `web/`, apply migrations with `pnpm-s migrate` and start the site with
   `pnpm-s dev` (port 3000). `pnpm-s` is `pnpm` with secrets injected; use it, or
   `secretspec run -- <cmd>`, only for commands that need secrets.
4. From the repository root, start the proxy that serves the public origin and
   forwards `/game-socket` to the game server on port 8080:
   `secretspec run -- node scripts/dev-proxy.mjs`
5. Export the browser game and start the game server (see [Game](#game)), then
   open [http://localhost:9000](http://localhost:9000).

To update an existing setup, apply new migrations with
`pnpm-s exec zen migrate deploy` from `web/`, export the game again and restart
the game server.

### Accounts and approval

After signing up, a user enters an approval code to unlock their account.
Approved admins generate, copy and delete unused codes in **Profile → Admin**.
A code approves one account and stays valid until used. New codes are 10 letters
and digits, without 0, O, 1, I and L; capitals, spaces and dashes do not matter.
Older six-digit codes still work. On a fresh database, sign up first, then have
the database operator set that account's role to Admin and its approved flag to true.

### Mailing list

The footer's **Join the market** form adds an address to a mailing list. Only
signed-in, approved members can use it, up to 5 times a minute and 20 a day per
account. The answer never says whether an address was already on the list. The
code is in `web/src/lib/newsletter.ts`.

- **Welcome email:** each address gets one, ever (`newsletter-welcome.ts`). It is
  sent after the response; a failed send is tried again at the next signup.
- **Unsubscribing:** every email must carry that address's own link,
  `/api/newsletter/unsubscribe?token=...`, which works signed out. Opening it
  changes nothing; its button does. For one-click unsubscribing, add the headers
  `List-Unsubscribe: <link>` and
  `List-Unsubscribe-Post: List-Unsubscribe=One-Click`.
- **Rejoining:** an unsubscribed address stays off the list when signed up again.
  If it is the member's own account address, the site emails it a link to confirm:
  valid for 24 hours, once, at most 3 a week.
- **Deleted accounts:** rows stay, and the account's own address is marked unsubscribed.
- **Admins** see the list at **/admin/newsletter**, with **Copy all**,
  **Download CSV** and **Send me a test**. Other emails to the list are sent by hand.

### Email

All email goes through `sendEmail` in `web/src/lib/email.ts`. With `SMTP_HOST` set
it uses SMTP (`SMTP_PORT`, default 587, `SMTP_SECURE`, `SMTP_USER`, `SMTP_PASS`,
`EMAIL_FROM`). Otherwise, with `EMAIL_OUTBOX_DIR` set, it writes `.eml` files there
(development default `storage/outbox`). With neither, nothing is sent.
`EMAIL_DAILY_LIMIT` caps the day's emails. Password reset links go out the same
way unless `RESET_EMAIL_WEBHOOK_URL` is set. The
[deployment guide](deploy/README.md) covers sending through Gmail.

## Worker (3D scanning)

The worker turns 3 to 20 photos of an item into a `.glb` model: MASt3R
reconstructs the scene, BiRefNet outlines the item in each photo, Open3D cleans up
and builds the mesh, and Blender unwraps it and renders the preview. In
development the web app queues jobs in Redis; the Runpod deployment uses
PostgreSQL. A CUDA GPU is strongly recommended. On WSL 2 it comes from the Windows
NVIDIA driver, so no Linux driver is needed.

One-time setup, from the repo root inside `devenv shell`:

```bash
# MASt3R (with DUSt3R) and BiRefNet, pinned as git submodules.
git submodule update --init --recursive
# If your checkout has no worker/mast3r gitlink, install the pinned revisions:
if [ ! -f worker/mast3r/requirements.txt ]; then
  git clone https://github.com/naver/mast3r.git worker/mast3r
  git -C worker/mast3r checkout f5209afc300cec36239a7ac992263f36847bbba0
  git -C worker/mast3r submodule update --init --recursive
fi
if [ ! -f worker/birefnet/models/birefnet.py ]; then
  git clone https://github.com/ZhengPeng7/BiRefNet.git worker/birefnet
  git -C worker/birefnet checkout 7982911c8eaf343995f73bf7d73f48a9a0e4fef6
fi
# PyTorch first: pick the build for your CUDA version (cu128 shown) from
# https://pytorch.org/get-started/locally/
pip install torch torchvision --index-url https://download.pytorch.org/whl/cu128
pip install -r worker/mast3r/requirements.txt
pip install -r worker/mast3r/dust3r/requirements.txt
pip install -r worker/requirements.txt
```

With `devenv up -d` running, start the worker with `worker-s`, and restart it
after changing its code. The model weights download from Hugging Face on first use.

- **Storage:** photos and models are kept in `SCAN_STORAGE_DIR`, which the web
  server and the worker must share (default `storage/scans`; a relative path starts
  at the repository root). Never point it at `/tmp`: that is cleared on restart, and
  players' scanned items would lose their models.
- **Retention:** the local worker deletes photos when a scan finishes or fails, and
  failed scans after 7 days. On Runpod a failed scan keeps its photos until the user
  deletes it, as the privacy page says.
- **Licenses:** MASt3R's code and weights are for non-commercial use only.
  BiRefNet's are MIT.

Settings, given as environment variables when starting the worker (for example
`SCAN_TARGET_TRIANGLES=2000 worker-s`):

| Variable | Default | Meaning |
| --- | --- | --- |
| `SCAN_TARGET_TRIANGLES` | 6000 | Size of the finished mesh |
| `SCAN_FLATTENING` | 20 | Passes that flatten lumps but keep edges, 0 = off |
| `SCAN_SMOOTHING` | 10 | Smoothing before simplification, 0 = off |
| `SCAN_VERTEX_SMOOTHING` | 2 | Smoothing of the finished mesh, 0 = off |
| `SCAN_MESHER` | `carve` | `poisson` builds the surface from the points alone |
| `SCAN_CARVE_CELLS` | 200 | Carving cells along the diagonal of the item's box |
| `SCAN_POISSON_DEPTH` | 7 | Poisson surface detail, 6 to 9 |
| `SCAN_POISSON_THREADS` | 8 | CPU threads for Poisson |
| `SCAN_OUTLINES` | 1 | 0 scans without BiRefNet's outlines |
| `SCAN_OUTLINE_MODEL_PATH` | | A local BiRefNet `model.safetensors` to use |
| `SCAN_SUBSAMPLE` | 8 | MASt3R sampling stride; 4 is denser and needs more memory |
| `SCAN_TEXTURE_SIZE` | 1024 | 512, 1024, 2048 or 4096 (2048 takes 16 MB of video memory per model) |
| `SCAN_TEXTURE_FORMAT` | JPEG | `png` keeps exact pixels, at over twice the file size |
| `SCAN_FAILED_RETENTION_DAYS` | 7 | Local worker only, 0 = until the user deletes the scan |
| `SCAN_PREVIEW_DEVICE` | `AUTO` | `CPU`, `CUDA` or `OPTIX` for Blender (the Runpod image uses `CPU`) |
| `BLENDER_BIN` | from devenv | Blender to use |

How a scan works (`worker/pipeline.py`):

- **Finding the item:** the points most photos outline are the item; the table or
  floor is found and removed. With fewer than three usable outlines, or if BiRefNet
  is missing or fails, the scan goes on without them.
- **Shape** (`volume.py`): every photo's depth map votes on a grid of cells.
  Space that two photos see through is removed, and cells nobody saw stay solid, so
  models are closed. If the result is less than half the item's size, the surface is
  rebuilt with Poisson, which rounds off thin parts.
- **Texture** (`photo_texture.py`): each spot takes its detail from the photo that
  sees it best, with exposure evened out over all photos. Colors of the floor are
  kept off the item.
- **Known limits:** a thin-walled open container (a cup) comes out filled, thin
  parts such as wheel spokes may have gaps, and an item among others on a shelf shot
  from one side fails. For a soft or missing side, take more photos of that side; no
  setting helps.

The log says what was done (outlined photos, doubted photos, openings that were
capped). `scan_timing` records give each stage's time; they are nested, so don't add
a stage to its parts. To compare settings, run the pipeline directly, for example
`SCAN_SUBSAMPLE=4 python worker/pipeline.py photos/*.jpg -o dense/model.glb`.

`worker/` is formatted and linted with [ruff](https://docs.astral.sh/ruff/):
`ruff format worker` and `ruff check --fix worker`. Changes reach cloud scans only
when the Runpod image is rebuilt.

## Store items from scans

In **My Stores → Add item** (or **Edit**), choose **A 3D model** and select a
finished scan. Models stand on the tables of a stall; pictures hang on its walls. A
model first shows the side its first photo saw; scroll or TURN L/TURN R turns it in
15° steps. Changing between picture and model returns a placed item to the
inventory. A scan that an item uses can't be deleted, and a scan stays private until
an item uses it.

- Each scan stores `<id>/model.glb` and `<id>/preview.png`. To make a missing
  preview, run from `worker/`:
  `python -c 'from pathlib import Path; from preview import generate_preview; generate_preview(Path("/path/to/scan/model.glb"))'`.
- `python orient.py` in `worker/` turns older scans to face their first photo. For one
  on a server, see "Turn an older scan" in `deploy/README.md`.
- A picture over 1024 pixels also gets a 1024-pixel copy (`<id>.frame.webp`) for the
  game (`?frame=1`). Older uploads have none, and the game gets the original.
- An account can upload 200 images in 24 hours, two at a time (`DAILY_UPLOAD_LIMIT` and
  `UPLOADS_AT_ONCE` in `web/src/lib/market/media.ts`). A store holds 200 items
  (`ITEM_LIMIT` in `web/src/lib/market/validation.ts`).
- The limits on scans, such as 30 in 24 hours, are in `web/src/lib/scan-config.ts`.
- The cleanup job (`pnpm media:cleanup` in `web/`, `dc run --rm cleanup` in a
  deployment) removes old unattached images, expired rate limits and sessions, and
  request receipts older than a day. Nothing runs it by itself; schedule it.
- A scan that never got its photos is removed once it is 10 minutes old, the next
  time anyone opens their scan list or starts a scan
  (`web/src/lib/scan-lifecycle.ts`).

## Game

The game is made in **Godot 4.7**. To use VSCode as its editor, open Editor > Editor
Settings > Text Editor > External, turn on Use External Editor, set Exec Path to your
VSCode executable and Exec Flags to `{project} --goto {file}:{line}:{col}`.

```sh
# Browser build. Reload the page afterwards.
godot --headless --path game --export-release Web ../web/public/game/index.html
# Game server on port 8080. Restart it after a change to the game.
secretspec run -- godot --headless --path game -- --server
```

Hold **C** to crouch. The server simulates all movement and clients predict their
own. It sends positions as packed snapshots (`game/scripts/server/snapshots.gd`):
players within 16 m every tick, others every second tick, and those standing still
less often. A client that is silent for a second (a background tab) gets none, and
is told how things stand when it is back (`Server._catch_up`).

### The mall (`retro_mall.tscn`)

`game/scenes/maps/retro_mall.tscn` has a lobby where players spawn, a concourse with
ten stalls, and a casino behind the lobby's entrance doors. The backend knows it as
world `retro_mall` (`WORLD_ID` in `game/scripts/server/server.gd` and
`web/src/lib/market/validation.ts`).

- **Player spawns** are the `Marker3D` nodes in the `spawn_point` group.
- **Stalls** are instances of `scenes/objects/store/stall.tscn` under `Stalls`, each
  with its own `number`. To add one, place another instance with the next number and
  raise `STALL_COUNT` in `validation.ts` to match.
- **Don't renumber stalls on a live server.** Saved placements and claims refer to
  them by number.

### Claiming a stall

Items can only be placed in a stall the player has claimed. At a stall's sign, press
**E** and pick one of your stores (at most three, created on the website). Each
player has one stall, showing one store.

- A stall is given up at its sign, by deleting its store, or by leaving the game for
  more than two minutes (`STALL_GRACE_MS` in `server.gd`).
- Its items then go back to the inventory, and the layout is saved for that store
  (`stall_layout_item`). Opening the store in any stall puts them back; items that no
  longer fit or exist are skipped.
- The backend decides all of this (`marketClaimStall`, `marketReleaseStall` and
  `marketPlace` in `web/src/lib/market/procedures.ts`). The game server checks that
  the player stands at the sign.

### Display surfaces (tables and walls)

Items are placed on nodes in the `display_surface` group, with `metadata/surface_id`
and `metadata/surface_kind` (`table` for models, `wall` for pictures). A stall names
its six from its number, such as `stall-3-table-left` and `stall-3-wall-back`;
`validation.ts` builds the same list. Placements are saved relative to their surface,
so a stall can be moved or turned in the editor.

**Don't scale surfaces.** Their usable size (3.6 × 1.4 m on tables, 5.4 × 2.2 m on
walls) is set by `TABLE_*` / `WALL_*` in `game/scripts/store/market.gd` and matching
constants in `validation.ts`. To resize, change both, and the models.

### Mall models (Blender)

The models in `game/resources/models/mall/` are built by scripts from the
measurements and the five palette colors in `tools/mall/layout.py`: charcoal
`#1E222A`, teal `#00A896`, coral `#FF4B4B`, cream `#F4F1DE` and steel blue `#457B9D`.

```sh
blender -b --factory-startup -P tools/mall/build_models.py  # models and mall_kit.blend
.devenv/state/venv/bin/python tools/mall/build_textures.py  # textures (needs numpy)
python3 tools/mall/build_scenes.py                          # scenes and materials
godot --headless --path game --import
godot --headless --path game --script "$PWD/tools/mall/bake_light.gd"  # floor and ceiling shade
godot --headless --path game --import
```

- **These overwrite edits made by hand:** `build_models.py` those in Blender,
  `build_scenes.py` those to the mall, stall and prop scenes in the Godot editor. To
  edit one model by hand, change it in `mall_kit.blend` and export it over its `.glb`
  (glTF binary, +Y up).
- **Bake the light again whenever something in the mall moves or changes shape**, or
  the old shade stays on the floor.
- Collision shapes are in the scenes. If a model changes shape, adjust its
  `CollisionShape3D` nodes.
- If a model keeps plain colors after an import, `touch` its `.glb.import` file and
  import again.

### Textures, lighting and graphics quality

**Graphics: High / Low** in the pause menu (`game/scripts/app/graphics.gd`) switches
the costly parts. High has shadows, glow and 2× anti-aliasing. Low has none of them
and draws at 75% resolution, except in a browser on Windows, where that is slower.
Phones and tablets start on Low, everything else on High.

- All textures are generated, so there is nothing to license. Grayscale ones only
  darken a palette color; the casino carpet has colors of its own.
- Import textures lossless with mipmaps and with "detect 3D" off: no GPU-compressed
  format works on both phones and desktops.
- Models use the shared materials in `game/resources/materials/mall/`, set in each
  `.glb.import` file. Texture coordinates are in meters.
- `game/scripts/world/mall_finish.gd` adds the shade, the ceiling glow and the floor
  reflections when the map loads, so the editor shows plain materials. Its shaders
  (`resources/shaders/mall/`) repeat the rooms' sizes and the places of the casino's
  neon, suits and sign from `layout.py`: change both.
- `mall_lighting.gd` runs the lights by group: `mall_shadow` (casts shadows),
  `mall_pulse` (the fountain) and `mall_flicker` (neon and arcade).
- Shadow lights look brighter, so High turns them and the ambient light down
  (`SHADOW_ENERGY`, `SHADOW_AMBIENT`). After changing a light, compare High and Low.
  Don't add reflection probes: with shadow lights they draw streaks.
- The lobby's arcade screens show items on display in the stalls
  (`game/scripts/world/arcade_row.gd`), and drawings when there are fewer than six.

### Draw calls

Each material of each model costs a draw call, and another for every shadow light
that reaches it. To keep the mall fast:

- **Merging:** when the map loads, `static_batcher.gd` merges the models under each
  `batch_unit` node, and all units of a `batch_region` with each other. Add new props
  made of several models to `batch_unit`. Never put anything that moves in a region.
  Interactive, scaled, see-through and shader-drawn models are left alone.
- **Materials:** a new palette color on an existing surface is free; a new roughness,
  texture or glow is not.
- **Shadows:** nothing that moves all the time may cast a shadow, because the lights
  around it then redraw theirs every frame.
- **Players:** those further away or out of sight are posed less often
  (`PlayerAvatar`, `NEAR_POSE`, `FAR_POSE` and `REST_DISTANCE`).
- **Hidden items:** `sightlines.gd` leaves out items behind walls. It holds the sizes
  of the doors and openings: if those change, change them there too.

### Loading time

The browser prepares a program for every kind of material and light, and the page
freezes meanwhile, worst on Windows. So:

- Use few kinds of materials. Every new shader costs each visitor a tenth of a second
  or more. Use omni lights only: one spotlight makes nearby materials prepare twice.
- `mall_warmup.gd` draws a sample of everything behind the loading screen. Add any
  material that only shows up later (such as chips or cards) to its `_samples()`.
- `game/web/shell.html` replaces programs Godot prepares but never uses, recognizing
  them by their first lines. **Check this after a Godot upgrade**: if nothing matches,
  the game still works but loads slowly.

### Browser download size

`exclude_filter` in `game/export_presets.cfg` lists files left out of the web build.
If the game starts using one of them, take it off the list, or it will be missing in
the browser only. The Docker build also runs `web/scripts/pack-game.ts`, which puts
hashes in file names and compresses them with Brotli (about 10.5 MB for a first
visit). Cache headers are in `web/next.config.ts` and `deploy/Caddyfile`.

### Text chat

**Enter** or **T** to type, **Enter** to send, **Esc** to cancel. Messages go to
everyone in the mall and are not stored. They are at most 200 characters, cleaned and
checked against a basic profanity list (`chat_filter.gd`), with a burst of five and
then one every two seconds. **Pause → Mute players** hides a player's messages on
your screen. The game server relays chat itself (`game/scripts/app/chat.gd`).

### Tokens

Tokens are play money: they can't be bought, sold, cashed out or handed over. A
player gets 10 the first time they enter the mall each day (midnight US Eastern
time). Unspent tokens carry over without a cap.

- **Storage:** `token_account` holds the balance and lifetime total, and
  `token_ledger` one row per change, never edited. The rules are in
  `web/src/lib/tokens/procedures.ts`; the game server calls them through
  `game/scripts/app/tokens.gd` with `GAME_SERVER_SECRET`.
- **Changes:** `Tokens.debit` and `Tokens.credit` take a `request_id` and apply it
  once, so a call that timed out can be repeated. A debit never takes a balance below
  zero (`INSUFFICIENT_TOKENS`).
- **Bets:** a debit that names a round records an open bet in `casino_bet`. It stays
  open until it is paid (`credit`), lost (`close_round`), called off (`void_bet`) or
  refunded (`refund_round`), and only one of these can happen.
- **Lifetime total:** casino winnings count up to 20 tokens a day
  (`CASINO_DAILY_EARN_CAP`); the balance is always paid in full. The daily tokens
  always count, refunds never.
- **On the website,** use `getTokenSummary(userId)` in `web/src/lib/tokens/summary.ts`.

### Casino

Behind the lobby's doors are eight slot machines, a roulette table, and tables for
blackjack, poker and baccarat. Use a machine or table (**E**, or USE on a phone) to
play. The game server decides every result with a cryptographic random source
(`game/scripts/casino/`); a client only asks. The card tables are played looking at
the cloth, with buttons on it; close the prompt or press Escape to get up.

| Game | Bets | Returns on average | Rules in |
| --- | --- | --- | --- |
| Slots | 1, 2, 5 or 10 a spin | 95% | `slots.gd` |
| Roulette (single zero) | 1–10 a spot, 50 a round | 97.3% | `roulette.gd` |
| Baccarat | 1–10 on each of three | Player 98.77%, Banker 98.98%, Tie 85.88% | `baccarat.gd` |
| Blackjack | 2, 4, 6 or 10 | 99.43%, played perfectly | `blackjack.gd` |
| Poker (limit hold'em) | Buy in for 10, 20 or 40 | Between players, less the rake | `poker.gd` |

- **Slots** pay, as a multiple of the bet: three Sevens 50, Tokens 25, Stars 15,
  Diamonds 10, Bars 5 or Cherries 5; any two Cherries 3; a Cherry on the first reel 1.
- **Roulette** pays 35 to 1 on a number, 2 to 1 on a dozen or column, 1 to 1 on the
  rest. The first bet starts a 25-second countdown for everyone.
- **Baccarat** is punto banco. Player and Banker pay 1 to 1 and a tie 8 to 1. There is
  no commission; a Banker win with a three-card 7 only returns the bet. The first bet
  starts a 20-second countdown.
- **Blackjack** is played alone against the dealer, with 40 seconds a move, then the
  hand stands. A blackjack pays 3 to 2 and the dealer stands on every 17. Double on two
  cards, split once; no insurance or surrender.
- **Poker** seats five. The blinds are 1 and 2; bets are 2, then 4 from the turn, at
  most four a round. The house keeps 1 chip in 20 of a pot that saw the flop, 3 at
  most. A player has 30 seconds a move, then checks or folds; twice running, or three
  times in their last ten turns, and they are stood up. Whoever sits down starts as the
  big blind, so with two or more others playing they wait until it reaches their seat.
  Getting up folds the hand (unless all in) and pays out the chips left. The pause menu
  keeps the seat.
- **The house's player** joins someone alone at the poker table (`poker_house.gd`). A
  good player beats it over time. `house_sits` in `poker_game.gd` turns it off.
- **Chips:** each chip on a table is one token. At roulette and baccarat, choose
  **Remove** and tap a bet to take chips back until the bets close.
- Baccarat and blackjack deal every card from a full 52, so counting is useless.
  Poker shuffles one pack a hand. Cards a player may not see are never sent to them.

Limits, pays and odds are constants at the top of the rules files, timings in
`casino.gd`, `baccarat_game.gd`, `blackjack_game.gd` and `poker_game.gd`. After
changing one, run the tests: they work out the new returns.

**How the money is kept safe:**

- Tokens are taken before a bet counts, and wins are paid to the account even if the
  player has left. Every request has an ID that is applied once.
- **If the game server stops in the middle of a round**, the next start refunds every
  bet still open. Poker players get the chips they had after the last finished hand,
  because a hand is settled for the whole table in one request (`casino-hand`). The
  refund is repeated a minute after the start and then every five minutes, because a
  bet the last run sent can still arrive late. Bets of the run that is on are left
  alone: every start makes an ID that is part of its rounds' names. This needs exactly
  one game server per database.
- If the backend can't be reached, new bets are refused (and returned if they were
  taken after all), and wins and take-backs are repeated until they go through. If it
  refuses to take a bet back, the chips go back on the table.
- The server checks every message: whole numbers, allowed bets and moves, the player's
  place and turn, and at most a burst of 12 requests, then one every 0.4 seconds.
- Chips passed back and forth at poker count once towards the lifetime total
  (`poker_tally.gd`).

**Changing the room:** the casino is built from `layout.py` like the rest of the mall
(`BACCARAT_*`, `BLACKJACK_*`, `POKER_*`, `CARD_*`). Slot machines are instances of
`slot_machine.tscn`, each with the next `number`. There must be exactly one of each
table. The camera and button places are at the top of each table's script.

### Phones and tablets

Phones and tablets get on-screen controls (`game/scripts/app/touch_controls.gd`):
a thumbstick, drag to look, and buttons for everything else. Computers never show
them, even with a touchscreen (`InputMode.handheld()`). Start a desktop build with
`THRIFT_TOUCH=1` to test them.

- The full-screen button also locks to landscape on Android. Safari on iPhone has no
  full screen for web pages: use **Share → Add to Home Screen** instead.
- Typing opens an HTML text box, so the phone's keyboard, autocorrect and paste work.
- Follow each finger's position, not the `relative` of its drag events: Godot mixes up
  the fingers in a browser.
- Signing in, on any device, is an HTML form too (`web_login.gd`), so password managers
  work. It appears only when the website session has ended.

### Game/API version check

The game and the API share a protocol version, so that an old browser tab can't
misread data after a deploy. `GAME_PROTOCOL` in `web/src/lib/market/validation.ts`
and `PROTOCOL` in `game/scripts/app/api.gd` must match. On a mismatch the API answers
`426`, and the game shows "Update required" with a Reload button.

Raise both in the same change whenever a deploy changes what the game sends or how it
reads answers, and **deploy the web app and the game server together**. In
development, restart the site and the game server and export the game again.

## Tests

**Game:** these run without a backend; without the address below, some never exit
while the development services are running.

```sh
THRIFT_API_URL=http://127.0.0.1:1 godot --headless --path game res://tests/<name>.tscn
```

| Area | Tests in `game/tests/` |
| --- | --- |
| Map, stalls, items | `stall_smoke`, `scan_model_smoke`, `media_smoke`, `arcade_smoke` |
| Looks and speed | `batch_smoke`, `finish_smoke`, `sight_smoke`, `avatar_smoke` |
| Movement and server | `crouch_smoke`, `snapshot_smoke`, `server_smoke`, `guard_smoke` |
| Screens and controls | `menu_smoke`, `ui_flow_smoke`, `chat_smoke`, `touch_smoke`, `touch_fingers_smoke` |
| Tokens and casino | `tokens_smoke`, `casino_smoke`, `wheel_smoke`, `takeback_smoke`, `tables_smoke` |
| Cards | `cards_smoke` (baccarat, blackjack), `poker_smoke` (rules), `holdem_smoke` and `seats_smoke` (table) |

`native_smoke` plays as a signed-in player against a real backend and game server;
`TEST_CASINO=play` or `cards` adds casino games.

**Web:** `test:market`, `test:tokens`, `test:newsletter`, `test:leaderboards`,
`test:account` and `test:auth` need a **disposable** Postgres on a 554xx port, where
they create and drop their own database (`test:level` and `test:pages` need none):

```sh
cd web
DATABASE_URL="postgresql://postgres@127.0.0.1:55432/postgres?schema=public" pnpm test:market
```

**Worker:** from `worker/`, run `python -m unittest discover -p "test_*.py"`.

**Deployment files:** `node --test scripts/deploy.test.mjs` from the repository
root. It starts no containers, and skips the parts that need Docker Compose or
Caddy when they are missing (`CADDY=/path/to/caddy` if it is not on the PATH).
