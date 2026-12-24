# Deploy Thrift Walk on Ubuntu

## Choose the deployment directory

Use an x86-64 Ubuntu server with Docker Engine, Buildx, the Compose plugin, Git LFS, and OpenSSL. Follow [Docker’s Ubuntu installation instructions](https://docs.docker.com/engine/install/ubuntu/). No GPU, Nix, Godot, or Node installation is required on the app host. The initial build downloads Godot export templates, JavaScript packages, and fonts. Budget at least 15 GB free for builds, plus space for PostgreSQL, uploads, and backups. Run builds before stopping a working release.

Keep using the directory, Compose project name, bind paths, and Caddy volumes that already own your data. Two layouts are supported:

| Layout | Working directory for Compose | Source checkout | Setting in private `.env.production` |
| --- | --- | --- | --- |
| Default server layout | Parent containing `docker-compose.yaml`, `.env.production`, and `thrift-walk/` | `./thrift-walk` | Compose defaults to this checkout |
| In-checkout opt-in | Repository root | `.` | Run `deploy/configure.sh --in-checkout` to use this layout |

All paths below are relative to the **Compose working directory**. For upgrades, skip initial configuration and follow **Update an existing server** below. The Ubuntu build needs the release's committed source and LFS objects. Local staged or untracked changes are absent from a server-side Git checkout.

## Fresh install

Point the domain's A record to the server. Publish an AAAA record only if IPv6 reaches the server. Allow TCP 80/443 to Caddy through both firewalls; UDP 443 enables HTTP/3. Keep the database, web, and game ports private. If another proxy already owns ports 80/443, retain your existing ingress configuration.

Install the host tools with `sudo apt install git git-lfs openssl` and confirm `docker compose version` and `docker buildx version` succeed. For a checkout at `/opt/thriftwalk/thrift-walk`, run:

```sh
cd /opt/thriftwalk
git -C thrift-walk lfs install --local
git -C thrift-walk lfs pull
./thrift-walk/deploy/configure.sh market.example.com you@example.com
sudo chown 1000:1000 storage/images storage/scans
sudo chmod 750 storage/images storage/scans
```

The script resolves the deployment directory from the checkout location, regardless of your shell’s working directory. It puts `docker-compose.yaml`, `.env.production`, `config/`, `database/`, and `storage/` together in `/opt/thriftwalk`. It copies the Compose and Caddy templates only when missing. With an existing top-level `.env.production`, run `./thrift-walk/deploy/configure.sh` without arguments to prepare missing directories using the existing configuration. Keep any existing `storage/models/`; the scan overlay defaults to the separate `storage/scans/` directory.

On first install the script creates a mode-600 `.env.production`, three independent credentials, `config/Caddyfile`, and host storage directories. It refuses to overwrite the env file. Protect and back up that file. Caddy uses the copied configuration in `config/`. PostgreSQL 18 stores its cluster under the `./database` bind mount at `/var/lib/postgresql`. The setup script creates the mount parent with mode 0711 so the container’s postgres user can traverse it. The image manages the private cluster directory beneath it. If a previous setup created the mount parent with mode 0700 and startup logs show a permission error at /var/lib/postgresql, run `sudo chmod a+x ./database` from the Compose directory (substitute your actual DATABASE_DIR if customized), then `docker compose --env-file .env.production up -d --wait`. Apply the change only to the mount parent. The web and dispatcher containers use UID:GID 1000:1000.

### Enable cloud scanning

The base stack provides the website and multiplayer game. **Enable the Runpod overlay for scan uploads and access to stored scan files.** The overlay starts one CPU dispatcher and mounts the same scan directory into web and dispatcher. It needs no Redis or GPU on Ubuntu. The base stack alone returns HTTP 503 for a new scan upload.

Add the following to the private `.env.production` using an editor. Supply real values for the key, transfer secret, and public origin:

```dotenv
# /opt/thriftwalk/.env.production
COMPOSE_FILE=docker-compose.yaml:thrift-walk/deploy/runpod/compose.yaml
RUNPOD_ENDPOINT_ID=rzkm43jcdkixzj
RUNPOD_API_KEY='<key with access to invoke and poll this endpoint>'
PUBLIC_ORIGIN=https://market.example.com
SCAN_TRANSFER_SECRET='<output of openssl rand -hex 32>'
```

**Put every password and key in `.env.production` between single quotes**, as here. Without them Compose reads a dollar sign as the start of a variable's name and quietly passes on something else: `ab$cd` becomes `ab`. The only sign is a warning such as `The "cd" variable is not set`. Write a single quote inside the value as `\'`. On a server that already runs, leave `POSTGRES_PASSWORD` exactly as it is, without adding quotes: the database keeps the password it was created with.

For the in-checkout layout, use `COMPOSE_FILE=docker-compose.yaml:deploy/runpod/compose.yaml`. Keeping the file list in the env file applies the same services to startup, updates, backups, and maintenance. Set `PUBLIC_ORIGIN` to the **production HTTPS origin** for the dispatcher. The GPU handler uses the signed URLs supplied in each job and needs no origin environment variable. Runpod must be able to reach the signed transfer URLs through your ingress without an interactive login. See the [worker deployment guide](runpod/README.md) for GPU image updates. A website deployment does not require publishing a GPU image.

Optional env settings include `DATABASE_DIR`, `IMAGES_DIR`, and `SCANS_DIR` for existing absolute bind paths. Create those exact directories first. For password recovery configure `RESET_EMAIL_WEBHOOK_URL` and `RESET_EMAIL_WEBHOOK_SECRET` for a service that delivers the email. Leave `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` empty: the site has no Google sign-in button, so setting them changes nothing for members.

The contact details the website shows (footer, Contact page, scan FAQ, Terms and Privacy) are settings, not code: `SITE_DISCORD_URL` is the community Discord invite (an `https://` link) and `SITE_CONTACT_EMAIL` is the address for support, privacy and legal requests. `configure.sh` writes both into a new `.env.production`; on a server set up before they existed, add the two lines yourself. `SITE_CONTACT_EMAIL` is required: Terms and Privacy tell people to use it for privacy and legal requests, so Compose refuses to start without it. Change either one and restart the `web` service (`docker compose --env-file .env.production up -d web`): no rebuild is needed, because the pages read them on each request. Leave `SITE_DISCORD_URL` empty and the site leaves the Discord link out.

The site sends its own email through an SMTP server: the welcome email each address gets once when it joins the mailing list, the link that confirms rejoining it after unsubscribing, and password reset links when `RESET_EMAIL_WEBHOOK_URL` is empty (the webhook wins when both are set). With `SMTP_HOST` empty nothing is sent: signups still work, the welcome email waits until a later signup of that address, an address that unsubscribed can't rejoin, and the sign-in page offers the contact details instead of password recovery. The settings, read on every send:

- `SMTP_HOST`: the server, such as `smtp.gmail.com`.
- `SMTP_PORT`: `587` (STARTTLS, the default) or `465` (TLS from the start).
- `SMTP_SECURE`: `true` for a TLS-only port other than 465; leave it empty otherwise.
- `SMTP_USER` and `SMTP_PASS`: the login. With a login, the connection must be encrypted or nothing is sent.
- `EMAIL_FROM`: the sender, such as `ThriftWalk <address>`; it falls back to `SMTP_USER`.
- `EMAIL_DAILY_LIMIT`: how many emails the site sends itself in a day, 240 when empty. Keep it under half of what the provider allows a day (Gmail: about 500), because the site's day and the provider's can overlap. Mailing list email may use half of it and password resets for accounts not yet approved a tenth, so approved members can always reset their password. Each account also gets at most 3 reset emails an hour. A reset over a limit is dropped without telling the person asking (the web log says why); a welcome email over the limit waits for a later signup.

To send through the team's Gmail account, thriftwalkcap@gmail.com:

1. Sign in to that Google account and turn on 2-Step Verification (Google Account → Security). Google only offers app passwords on accounts that have it.
2. Create an app password at https://myaccount.google.com/apppasswords (name it ThriftWalk). Google shows 16 letters once; copy them without the spaces.
3. Put these lines in `.env.production` (`configure.sh` writes empty ones on a new install; add them yourself on an older server):

   ```dotenv
   SMTP_HOST=smtp.gmail.com
   SMTP_PORT=587
   SMTP_USER=thriftwalkcap@gmail.com
   SMTP_PASS='<the 16-letter app password>'
   EMAIL_FROM='ThriftWalk <thriftwalkcap@gmail.com>'
   ```

4. Restart the web service: `docker compose --env-file .env.production up -d web`.
5. Check it: an administrator opens **/admin/newsletter** and presses **Send me a test**, which emails the welcome email to their own account's address. If it fails, the web log (`docker compose --env-file .env.production logs web`) has a line starting `email: sending by smtp failed` with the error code.

Gmail sends as the account itself, so `EMAIL_FROM` must use the same address (or an alias added to that Gmail account). A personal Gmail account can send only a few hundred messages a day: plenty for welcome emails and password resets, not for emailing a large list at once. For that, use a mail service with its own SMTP settings. Revoking the app password in the Google account stops the site's email at once.

### Memory ceilings

Every service has a ceiling for memory, so that one running wild cannot take the whole server down. The one that reaches its ceiling is stopped and started again by itself; the others keep running. The defaults suit a server with 4 GB of memory. They are ceilings, not reservations: an idle site uses well under 1 GB. On a server with more or less memory, set your own in `.env.production` and run `dc up -d` (`dc` is defined under **Start and check** below):

| Setting | Default | What for |
| --- | --- | --- |
| `WEB_MEMORY` | `2g` | The website and its API. It holds each scan's photos in memory while they arrive: about 100 MB when idle, and up to 750 MB more for one scan at the largest size (20 photos of 10 MB). It lets in only as many uploads at once as fit: one of the largest size at `1g`, two at `2g`, five at `4g`. On a 2 GB server use `1g`. |
| `POSTGRES_MEMORY` | `1g` | The database |
| `GAME_MEMORY` | `512m` | The game server |
| `CADDY_MEMORY` | `512m` | Caddy |
| `TOOLS_MEMORY` | `1g` | `migrate` and `cleanup`, which run only for a moment |
| `DISPATCHER_MEMORY` | `256m` | The Runpod dispatcher |

`0` means no ceiling. To see what each service uses now, run `docker stats --no-stream`. If one keeps restarting, `sudo journalctl -k | grep -i 'out of memory'` shows whether it reached its ceiling. Building the images is not covered by these ceilings.

### Start and check

Define this shell function again when opening a new SSH session. Run it from the Compose working directory:

```sh
dc() { docker compose --env-file .env.production "$@"; }
dc config -q
dc config --services
dc build
dc up -d --wait --wait-timeout 300
dc ps -a
dc logs --tail=60 migrate web game caddy
```

The Runpod configuration must list `scan-dispatcher` in `dc config --services`. Avoid publishing full rendered Compose config or signed URLs in logs. The `migrate` container must exit 0 before web starts. The internal web probe uses the shared game credential. Caddy deliberately returns 404 for public `/api/health`. Game waits for web, then Caddy waits for both. Check `dc ps scan-dispatcher` and `dc logs --tail=40 scan-dispatcher` if using the overlay.

### First administrator and acceptance checks

Sign up at `/sign-up`. New users reach the approval prompt. The migration grants approval to existing Admin accounts so they can issue invitations. For a database without an admin, register the intended operator's account first, verify its identity, then open:

```sh
dc exec postgres psql -U thriftwalk -d thriftwalk
```

At the psql prompt, enter the exact email when asked, verify the returned ID, and use that ID in the second prompt:

```sql
\prompt 'Operator email: ' email
SELECT id, email, role, approved FROM "user" WHERE email = :'email';
\prompt 'Verified operator ID: ' uid
UPDATE "user" SET role = 'Admin', approved = true
WHERE id = :'uid' AND email = :'email' RETURNING id, email, role, approved;
\q
```

Verify exactly one updated account. Open **Profile → Approval Codes** and generate a code. In another browser session, sign up, redeem that code, and open the originally requested page. The code disappears from the admin list on refresh. Unused codes can be copied or deleted and have no expiration date. A signed-out request to `/api/market/session` should return 401; an unapproved session returns 403. Confirm an approved account can open `/play`, join the game, and load listing media. Both browser and dedicated exports come from the same Godot build. On a clean import the Tiny Store FBX references five missing PavingStones127/Concrete025 texture files and Godot skips them. The existing Next.js build also reports a ZenStack dynamic-require warning. Both exports and the standalone web image built with these warnings during the deployment rehearsal.

For cloud scans, upload 3–20 photos as an approved user. Check that the job completes and its GLB and preview remain available after web/dispatcher recreation. A real submission invokes the paid endpoint. A healthy web container alone does not verify public TLS, callback reachability, or GPU reconstruction.

## Update an existing server

1. Record the running source revision and image IDs (`dc images`), the Compose files, bind paths, and project name. Preserve any locally customized Caddyfile or Compose settings. For older in-checkout deployments add `THRIFT_SOURCE_DIR=.` to the existing env file. Keep existing credentials, especially the database password. Changing its env value alone does not change the PostgreSQL role password.
2. Drain pending and processing scans before maintenance. Pause new uploads and check the queue in PostgreSQL with `SELECT status, count(*) FROM scan_job GROUP BY status;`. When moving from a local worker or another host, copy the entire previous scan root to the configured scan bind path, preserving per-job directories. Stop the old worker before starting the dispatcher. If old data lives in named volumes, restore it into the target bind paths first.
3. Take a consistent backup as described below. Fetch the desired release in the source checkout and run `git lfs pull`. In a separate deployment directory, merge the release’s `thrift-walk/docker-compose.yaml` into the active parent `docker-compose.yaml`. Its `x-limits` and `x-app` blocks, with the `<<:`, `mem_limit`, `cap_drop` and `cap_add` lines of each service, set the memory and process limits (see **Memory ceilings** above). Then update your active `config/Caddyfile`; `configure.sh` never replaces an existing copy. If you never changed it, keep a backup of it and copy the checkout’s `deploy/Caddyfile` over it. If you did, compare the two files and carry over every one of these blocks:
   - `(log_without_tokens)` at the very top, and the two `log` blocks in the global options under it. Without them Caddy's log shows the secret links for password resets and scan files whenever a request fails.
   - `(security_headers)` and the line `import security_headers` at the top of the site block. They replace the older `header` block with HSTS, `nosniff` and frame protection.
   - `@game_assets`. With the old one Caddy marks the game's files `no-cache`, and returning players ask for each of them again.
   - `@uploads`, `@stall_image` and `@other_requests` with their `request_body` limits in the last `handle` block: 215MB for a scan's photos and results, 11MB for a stall image, 1MiB for every other request to the web app. Without them Caddy passes request bodies of any size to the web app.
   - `handle_errors` at the end of the site block: what visitors see while the web app or the game server is down.

   After editing it, check it with `dc run --rm --no-deps caddy caddy validate --config /etc/caddy/Caddyfile`, then run `dc restart caddy`, not `caddy reload`: Compose mounts that one file, and many editors (and `sed -i`) save by writing a new file in its place, which a running container never sees, so a reload would quietly load the old settings. Check `dc logs --tail=20 caddy` for errors after the restart. In particular, the web health probe must send its service credential. Add the overlay/env settings above when enabling Runpod. Create the scan directory and set ownership and permissions as in the fresh install.
4. Run `dc config -q`, check `dc config --services`, then `dc build` and `dc pull postgres caddy` (their newest fixes; PostgreSQL stays on version 18). A failed build leaves the running containers in place. For cutover, stop the app services as in the backup procedure, take a final consistent backup if writes resumed, then run `dc up -d --wait --wait-timeout 300` and repeat the acceptance checks. PostgreSQL migrations run automatically. Existing non-admin users need approval after this upgrade.
5. If startup fails, inspect `dc ps -a` and `dc logs --tail=100 migrate web game caddy` plus dispatcher logs. Preserve failed migration details. For rollback use the matching previous source/configuration and images. If the old app is incompatible with a migrated schema, restore the pre-upgrade database and files to fresh paths before restarting it. Retain the original paths through verification.

Ordinary `dc down` and recreation preserve host data and named volumes. `down -v` removes Caddy’s certificate/config volumes. Keep PostgreSQL on major version 18 until a planned major upgrade. Run `dc run --rm cleanup` periodically to remove old unattached marketplace images, expired rate-limit buckets, expired sessions, and request receipts and called-off bet markers older than a day. The deployment does not schedule it: add it to the host's cron or a systemd timer. Every service keeps at most 5 log files of 20 MB (the `x-logging` block in `docker-compose.yaml`); containers created before that block existed only take it up after `dc up -d --force-recreate`. Keep one game server and one dispatcher per database.

### Delete a member's account

When a member asks for their account to be deleted, look it up by its exact email. This only prints the account and what would be deleted:

```sh
dc run --rm cleanup pnpm run account:delete --email member@example.com
```

Check that it is the right account, then delete it with the ID that was printed:

```sh
dc run --rm cleanup pnpm run account:delete --id the-printed-id --confirm
```

This removes the account with its stores, items, scans, pictures, wishlist and tokens, including the files on disk. It cannot be undone, and older backups still contain the account. If it stops while removing files, run the second command again to finish. The member's own mailing list address stays on file as unsubscribed. On a development machine, run `pnpm-s account:delete` with the same options from `web/`.

### Turn an older scan

Scans finished before new scans faced their first photo keep the turn they were given. `worker/orient.py` turns them, but it needs the worker's Python packages and Blender, which this server and its images do not have. Run it on a development machine (inside `devenv shell`, see the main README) on a copy of the scan's folder, then copy the result back. With the Runpod overlay enabled, from the deployment directory, copy the folder out:

```sh
scan="the scan's id"
dc run --rm --no-deps -T --entrypoint tar web -C /data/scans -czf - "$scan" > "scan-$scan.tgz"
```

On the development machine, unpack it, run `python orient.py --turn 90 /path/to/<id>` from `worker/` (the docstring in `worker/orient.py` explains the angle), look at the new `preview.png`, then pack the folder again with `tar -czf scan-<id>-turned.tgz -C /path/to <id>`. Back on the server, unpack it through the web container, which writes the files as the containers' user (1000:1000) so the web app and dispatcher can still read them:

```sh
dc run --rm --no-deps -T --entrypoint tar web -C /data/scans -xzf - < "scan-$scan-turned.tgz"
```

The script keeps the originals as `model.before-turn.glb` and `preview.before-turn.png` in the same folder; copy those back over `model.glb` and `preview.png` to undo. Players see the turned model the next time the game loads it.

## Backup and restore

Run these commands in Bash from the configured deployment directory. The web container reads the actual image and scan mounts, including custom host paths. Quiesce writes and drain cloud jobs first. Pause scheduled cleanup during backup. The following backup leaves app services stopped so you can perform maintenance or restart them after verifying the archive:

```sh
set -e
umask 077
backup="backups/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$backup"
dc stop caddy game
if dc config --services | grep -qx scan-dispatcher; then dc stop scan-dispatcher; fi
dc stop web
dc exec -T postgres pg_dump -U thriftwalk -d thriftwalk -Fc > "$backup/database.dump"
dc run --rm --no-deps -T --entrypoint tar web -C /data/media -czf - . > "$backup/images.tgz"
if dc config --services | grep -qx scan-dispatcher; then
  dc run --rm --no-deps -T --entrypoint tar web -C /data/scans -czf - . > "$backup/scans.tgz"
fi
cp .env.production docker-compose.yaml config/Caddyfile "$backup/"
dc exec -T postgres pg_restore --list < "$backup/database.dump" > /dev/null
gzip -t "$backup"/*.tgz
# After a backup-only maintenance window:
dc up -d --wait --wait-timeout 300
```

Copy the private backup off-server. Also preserve any custom overlays, the exact source revision, and Caddy named volumes if you want to retain issued certificates. Protect the dump as credential-bearing data. If scan storage exists on a previous host or outside the configured mounts, archive it separately before switching.

Restore into a **fresh deployment directory and empty database/media/scan paths**, using the original release, Compose project settings and saved environment. Check custom bind paths in the restored env before starting anything. Restore the saved Caddyfile to `config/Caddyfile`. Prepare bind directory permissions as above. With `backup` pointing to the chosen archive:

```sh
dc config -q
dc build
dc up -d --wait postgres
dc exec -T postgres pg_restore --exit-on-error --no-owner -U thriftwalk -d thriftwalk < "$backup/database.dump"
dc run --rm --no-deps -T --entrypoint tar web -C /data/media -xzf - < "$backup/images.tgz"
if dc config --services | grep -qx scan-dispatcher; then
  dc run --rm --no-deps -T --entrypoint tar web -C /data/scans -xzf - < "$backup/scans.tgz"
fi
dc up -d --wait --wait-timeout 300
dc ps -a
```

Recheck login, approval, listings, game admission, and a stored scan preview. If startup fails after restoring, inspect the one-shot migration logs before opening traffic. A fresh PostgreSQL 18 cluster must mount the parent `/var/lib/postgresql`. Migrations on startup bring the restored schema to the selected release.
