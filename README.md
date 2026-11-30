<h1 align="center">KKaraoke - Karaoke for any song, in your browser</h1>
<p align="center">
    <a href="https://hub.docker.com/r/kwang1012/kkaraoke">
        <img src="https://img.shields.io/badge/-Docker%20Image-blue?logo=docker&labelColor=white" alt="Docker">
    </a>
    <a href="https://buymeacoffee.com/bruce1198w">
        <img src="https://img.shields.io/badge/Buy%20me%20a%20coffee--yellow.svg?logo=buy-me-a-coffee&logoColor=orange&style=social" alt="Buy me a coffee">
    </a>
</p>

<p align="center">
    <img src="https://imgur.com/xkm7lKt.gif" />
</p>

<h3 align="start"><a href="https://kkaraoke.app">DEMO: kkaraoke.app</a></h3>

<!-- Demo video: drag an .mp4 into the GitHub editor for this file and paste the
     https://github.com/user-attachments/... link it produces on its own line here. -->

---

- [Quick commands](#quick-commands)
- [Setup](#setup)
  - [(Recommended) Docker](#docker)
  - [Local environment](#local-environment)
  - [(Optional) Preprocess tracks](#optional-preprocess-tracks)
- [About](#about)
  - [Easy Deployment](#easy-deployment)
  - [Open-Source and Free](#open-source-and-free)
- [FAQs](#faqs)
  - [Can I run KKaraoke on my device?](#can-i-run-kkaraoke-on-my-device)
  <!-- - [Are there any limitations?](#are-there-any-limitations)
  - [How does KKaraoke work?](#how-does-kkaraoke-work)
  - [How do I use KKaraoke?](#how-do-i-use-kkaraoke) -->
- [Disclaimer](#disclaimer)

---

## Quick commands

| Task | Command |
| --- | --- |
| Install everything (first time) | `npm run install:all` |
| Run API + worker + frontend locally | `npm run dev` |
| Run the whole stack in Docker | `docker compose up --build` (open http://localhost:8080) |
| Stop Docker | `docker compose down` |
| Backend tests | `npm test` (or `cd backend && uv run pytest`) |
| Frontend typecheck / tests | `cd frontend && yarn typecheck && yarn test` |
| Production frontend build | `npm run build` |
| Deploy frontend / backend / both | `./deploy.sh frontend` / `./deploy.sh backend` / `./deploy.sh` (`-n` for a dry run) |

---

## Accounts, rooms and permissions

**Who you are.** Everyone is either *signed in* (an account) or a *guest* (no account, a name and picture kept on that
device). Only signing in gives extra abilities; "guest" is not a lesser account, just the absence of one.

**Your profile.** A name and a picture. An account has one that follows it to every device; a guest's lives on the device.
Inside a room you can use a different name and picture for that room only (**Profile → Only in this room**), and
**Use my main profile here** goes back. Your main profile is unchanged elsewhere. Signed in, the room profiles are saved on
the account with the main one, so every device shows the same; a guest's stay on the device.

**Rooms and roles.**

| Role | Who | Does |
|---|---|---|
| Owner | Opened the room (a signed-in account, or a guest in their own device room) | Opens the jam and shares its code |
| Singer | Joined someone's room with its code or link | Adds songs; clears, shuffles, skips, reorders and removes, like the owner |
| Player | One of the owner's devices | Plays the audio; its other devices are remotes |

A jam is a shared remote: once you are in it you can run the queue. The owner is only the one who opened it. A signed-in
account's room id is the account id, so all its devices share one room. A TV paired to an account counts as that account,
except for `/admin` and linking other devices.

| | Guest | Singer in a jam a signed-in host opened | Signed in |
|---|---|---|---|
| Add a song that is already processed | yes | yes | yes |
| Add a song that needs processing (a GPU job) | no | yes | yes |
| Open a room, download, look up lyrics | no | no | yes |
| Clear, shuffle, skip, reorder, remove in a jam | yes | yes | yes |
| `/admin` | no | no | only the emails in `ADMIN_EMAILS` |

Anyone who has a room's id or code can use it; the server does not check who is asking, only (for songs that need
processing) whether a signed-in host opened the room.

**Registration** is invite-only unless `VITE_OPEN_SIGNUP=1` (see below).

## Setup

### Account requests and approval

Visitors can choose **Sign in or request an account → New here? Request an account** and submit their name and email.
Open **Admin → Requests** to approve or decline. Approval emails an invitation; the applicant follows the link and
sets their password in the app. Pending requests do not create an account or grant host access. Requests are deduplicated
by email; submitting again does not undo an admin decision. **Forgot your password?** also handles expired invitation links.
The app's existing permission model applies: signed-in hosts can use admin pages and review requests.
Users can submit requests before invitation email credentials are configured. Requests stay pending until an admin
completes invitation setup; missing email settings do not hide the request form.

One-time server setup (daily approvals require no Supabase dashboard):

1. In `backend/.env`, set `AUTH_REQUIRED=1`, `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`, and `PUBLIC_APP_URL`
   (the public web app origin, e.g. `https://kkaraoke.app`). The service key stays on the backend; never add it to a frontend build.
2. Configure frontend `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` as for existing host sign-in.
3. Keep public Supabase sign-ups disabled. Configure a custom SMTP provider for Supabase email delivery and allow `PUBLIC_APP_URL/?setup=1`
   in Auth redirect URLs. Invitation emails must use the confirmation link. Use a web URL even when users normally use the desktop app.
   Supabase's default email service only sends to project team members; it cannot deliver invitations to other users.
   See [custom SMTP setup](https://supabase.com/docs/guides/auth/auth-smtp).
4. Run `cd backend && uv run python scripts/catalog_db.py init` to apply the registration table migration, then restart the API
   and rebuild the frontend. Existing host accounts continue to work.

### Signing in a TV (Google TV app)

A TV has no good way to type a password, so it pairs with a signed-in phone instead: the TV shows a code and a QR code, you
open `/link` on your phone (signed in), check that the code matches and approve it. The TV then gets a token of its own from
the API (`/auth/device/*`): it names the same account, so the TV shares your room, and it can host rooms and add songs, but it
cannot open `/admin` or link other devices, it expires after 30 days (renewed while the TV is in use), and **Sign out of this
TV** revokes it at once. Tokens are kept in Redis, so a Redis reset signs every TV out. Nothing needs configuring: the signing
key is derived from `SUPABASE_SERVICE_ROLE_KEY` unless you set `DEVICE_TOKEN_SECRET`. Deploy the API and the web app together
(`./deploy.sh`), since the TV links people to the web app's `/link` page.

### Open sign-up, email codes, Google and Spotify (optional)

With `VITE_OPEN_SIGNUP=1` the sign-in dialog is email-first: enter an email, get a 6-digit code, and a new address gets an
account automatically (no password needed; "Use a password instead" remains for invited accounts). Google and Spotify buttons sit below.

1. In Supabase, enable email sign-ups. In **Authentication → Email Templates**, add `{{ .Token }}` to the *Magic Link* and
   *Confirm signup* templates so the email shows the code. Configure custom SMTP (the default sender only reaches team members).
2. Google: enable the provider with your Google OAuth client. Spotify: enable the **Spotify** provider with your Spotify app's
   client ID and secret. For both, the provider-side redirect URI is `https://<project-ref>.supabase.co/auth/v1/callback`.
3. Add your site (and `http://localhost:3000` for dev) under Supabase **URL Configuration → Redirect URLs**.
4. **Set `ADMIN_EMAILS` (comma-separated) in `backend/.env` first.** Without it every signed-in account can open `/admin`.

### Importing Spotify playlists

Create an app at <https://developer.spotify.com/dashboard>, add `https://<your site>/spotify/callback` as a redirect URI
(`http://127.0.0.1:5173/spotify/callback` for local dev) and build the frontend with `VITE_SPOTIFY_CLIENT_ID=<client id>`.
Signed-in users then get **Import from Spotify** on the home page: connect (PKCE, no secret; tokens stay in the browser), pick a
playlist, and its songs (up to 200) are matched to YouTube Music recordings like the charts are. Spotify limits new
Development-mode apps to 5 users and only returns the songs of playlists the user owns or collaborates on.
The desktop app can't connect (Spotify only redirects to http(s)).

The Requests inbox shows invitation failures and lets you retry; requests are marked invited only after Supabase accepts
the invitation. A request stuck while sending can be retried after two minutes. Supabase email limits still apply.
See [Supabase invitations](https://supabase.com/docs/guides/auth/users#inviting-users) for delivery and redirect configuration.

### 1. Create your settings file

KKaraoke finds songs, albums and playlists on YouTube Music, which needs no account or API key.

```bash
cp backend/.env.example backend/.env
```

Configure the shared Cloudflare D1 catalog below before starting the API or worker. R2 is required when API and workers use separate disks.

### 2. Run it

Pick one.

#### Option A: Docker Compose (recommended)

Requires [Docker](https://docs.docker.com/get-docker/). Runs Redis, the API, the Celery worker
and nginx as separate containers, each restarted on its own if it dies.

```bash
docker compose up --build
```

Then open **http://localhost:8080**. The first build takes a few minutes (it installs PyTorch),
and the first song you play downloads the separation model, so expect a wait. Songs are stored
in `backend/storage`; the model is kept in a Docker volume. Stop with `docker compose down`.

For an NVIDIA GPU (needs the NVIDIA Container Toolkit on the host), add the GPU file:

```bash
docker compose -f docker-compose.yml -f docker-compose.gpu.yml up --build
```

**One-line start/stop.**

```bash
./docker.sh up          # worker in Docker (add `gpu` for NVIDIA)
./docker.sh up local    # worker on your Mac (Apple GPU); log in .local-worker.log
./docker.sh down        # stop everything
./docker.sh status      # containers + where the worker runs
```

**Processing speed.** Removing the vocals from a 4-minute song takes roughly 5 minutes on a
10-core CPU in Docker (about 1.1 to 1.3 s of compute per second of audio), and roughly 2 minutes
with an Apple GPU (MPS) or less with an NVIDIA GPU. Docker on a Mac can't use the Apple GPU, so to
get it keep everything else in Docker and run only the worker on your Mac:

```bash
# 1. redis, api and web in Docker; Redis is published on localhost:6379 for the host worker
docker compose -f docker-compose.yml -f docker-compose.local-worker.yml up -d --build
# 2. make sure the Docker worker is not also running (it would take jobs and be slow)
docker compose stop worker
# 3. the worker, on your Mac (REDIS_AUTOSTART=0: fail instead of starting a second Redis)
cd backend && uv sync
REDIS_AUTOSTART=0 uv run celery -A services.process_request.celery worker -l info -Q urgent,celery --concurrency=1 --pool=solo
```

Start the worker only after step 1, and use it with the same `backend/` folder (the Docker API
and the host worker share `backend/storage`). If step 1 fails with "port is already allocated",
something else is using `localhost:6379` (for example a Redis container or `redis-server` started
for local development): stop it first. Give Docker enough memory too; the default 8 GB is tight
while separating a song.

#### Optional: run separation and Whisper on a Modal GPU

Separating the vocals and transcribing lyrics (Whisper) are the slow steps. To run them on a
[Modal](https://modal.com) GPU instead of your own machine (the worker falls back to doing them
locally if Modal can't be reached; a container is started while the audio downloads, so it is ready
when needed):

```bash
cd backend
uv sync --extra modal
uv run modal setup                  # once: logs in to your workspace
uv run modal deploy modal_app.py    # deploys the `kkaraoke` app
echo "USE_MODAL=1" >> .env
```

In Docker or on a server, give the worker `MODAL_TOKEN_ID` and `MODAL_TOKEN_SECRET` (create them in
the Modal dashboard) and install the extra (`uv sync --extra modal`). `MODAL_GPU` (default `T4,L4`, tried in order)
`MODAL_IDLE_SECONDS` (default 60: how long an idle container stays up, and is billed) and `MODAL_APP_NAME` are optional. Whisper uses `WHISPER_MODEL`. Redeploy after changing `modal_app.py` or `services/demucs`.

#### Option B: Single container

Everything (Redis, API, worker, nginx) in one image:

```bash
docker build -t kkaraoke .
docker run -it --rm -p 8080:8080 -v $(pwd)/backend/storage:/app/backend/storage --env-file ./backend/.env kkaraoke
# NVIDIA GPU: add --gpus all
```

Then open **http://localhost:8080**. The image serves the frontend and API from the same
address, so it works from any host. To pin the API to a different address, build with
`--build-arg APP_ADDR=host:port`. The container exits if any of its services dies; add
`--restart unless-stopped` (and drop `--rm`) to have Docker bring it back.

#### Option C: Local development

Prerequisites: [uv](https://docs.astral.sh/uv/), ffmpeg on your PATH, and Node 22 with
Corepack (`corepack enable`; the frontend uses Yarn 4). Redis is started for you if none is
running (via Docker, or a local `redis-server`), as long as `REDIS_HOST` is local. Set
`REDIS_AUTOSTART=0` to disable that, and `CORS_ORIGINS` to restrict which origins may call the
API (see `backend/.env.example`).

### Shared catalog and file storage

**Cloudflare D1 is the catalog.** Every API and worker uses the same `CLOUDFLARE_ACCOUNT_ID`,
`CLOUDFLARE_API_TOKEN`, and `D1_DATABASE_ID` in `backend/.env`. Create a custom Cloudflare API
token with **Account → D1 → Edit**, scoped to your account (this is separate from R2 access keys).
The token stays on the backend; it is never sent to the browser.

Initialize the database once, before starting the services:

```bash
cd backend
uv run python scripts/catalog_db.py setup  # creates/reuses karaoke-catalog if no database UUID is configured
uv run python scripts/catalog_db.py import --skip-redis  # one-time import of existing R2/disk manifests
uv run python scripts/catalog_db.py status
```

`setup` writes the selected database ID to `.env`; share that configuration with every API and
worker. `init` applies the schema to an already configured database. Import is repeatable and
preserves existing manifests and deletion tombstones. It reads small legacy metadata files but
never downloads audio. Omit `--skip-redis` to recover additional old song titles from Redis.

Singing scores (rankings) and each user's order history also live in D1. After `init` has applied
the new tables, copy what Redis already holds once with
`uv run python scripts/redis_to_db.py` (add `--delete` to drop the copied Redis keys afterwards).
Rooms, queues, jam state and join codes stay in Redis; the admin Rooms tab shows them.

D1 stores song metadata, asset availability/versions/sizes, lyric provenance and line counts,
and durable job status/progress/results. Playback readiness requires published vocal and
instrumental assets; lyrics and melody are independent. Lists and status checks query D1,
without inspecting cached files, listing the bucket, or downloading audio.

**R2 stores bytes.** Configure `R2_ENDPOINT_URL`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`
and `R2_BUCKET`. New files use immutable content-addressed R2 keys. A manifest becomes ready only
after its upload succeeds. Reads use the manifest version to validate the local copy and fetch
on a cache miss; a rebuild therefore invalidates old melody/audio copies on every machine.
Without R2, file storage is local and API/worker must share that disk, while the catalog still uses D1.

`backend/storage` (`STORAGE_DIR`) is disposable cache when using R2. Keep **`backend/data`
(`DATA_DIR`) durable**: it holds snapshots and retry journals for uploads not yet published.
Compose mounts both directories separately. On different machines, each worker must retain its
own outbox until its pending uploads complete. Startup does not sync the bucket. Background
maintenance retries outgoing uploads and dispatches unfinished D1 jobs; Redis remains the broker
and live room state, rather than the durable processing record.

From the repo root, start Redis (if needed), the API, the worker and the frontend with one command:

```bash
npm run dev      # or ./dev.sh   (first time: npm run install:all)
```

Worker output is written to `.local-worker.log` (`tail -f .local-worker.log` to follow it).

The admin worker page reads Redis snapshots. Each solo worker publishes a heartbeat every five
seconds and updates its task snapshot when tasks change; snapshots expire after 20 seconds.
Restart workers after upgrading to enable this publisher. The page does not send Celery control
requests, so a busy worker can still report its status.
Ctrl+C stops the services, allowing up to five seconds for shutdown before forcing remaining jobs to exit.

Or run each piece yourself in three terminals:

```bash
# 1. API (http://localhost:8000)
cd backend
uv sync
uv run uvicorn main:app --reload --port 8000
```

```bash
# 2. Celery worker (downloads audio and removes the vocals)
cd backend
uv run celery -A services.process_request.celery worker -l info -Q urgent,celery --concurrency=1 --pool=solo
```

```bash
# 3. Frontend (open the URL it prints)
cd frontend
cp .env.example .env    # VITE_API_ADDR=localhost:8000
yarn
yarn start
```

### Duet lyrics

When a TTML provider supplies singer parts, lyrics show each singer with a consistent color and
left/right placement; shared parts appear in the center. Overlapping parts keep independent word
highlighting. Provider names are used when available; otherwise parts are labeled Singer 1 and Singer 2.
On mobile, singer parts use labeled, stacked rows. Explicit LRC markers such as 男：, 女：, and 合：
are also converted into singer parts, including in existing cached sheets.

In the lyrics editor, use each line's **Singer part** selector to assign Singer 1, Singer 2, Together,
or Unassigned, then save. Assignments are stored with the lyrics. Existing cached lyrics need
**Refresh lyrics** to fetch newly supported provider metadata; refreshing replaces manual edits.

### Troubleshooting

- **`container name ... is already in use`** after a failed `docker compose up`: run
  `docker compose down`, and if the name is still taken restart Docker Desktop.
- **Songs stay "processing"**: check the worker logs (`docker compose logs worker`); failed
  downloads or separations now show an error icon on the song.

### (Optional) Preprocess tracks

If you want to preprocess the tracks so that the users can immediately enjoy the vocaless music, you can preprocess the tracks in advance. 

```
cd backend
uv run python -m scripts.process_default_queue
```

---

## Hosting the frontend on Cloudflare Workers

The frontend is static and is served from Cloudflare Workers (see `frontend/wrangler.toml`). Build it
with `VITE_API_ADDR=<your-api-host> yarn build` and publish with `npx wrangler deploy`, or run
`./deploy.sh frontend`. The backend (API, Redis, worker) runs on your own machine or server; `GET /api/health`
reports whether Redis and a worker are up. Pushes to `main` redeploy the frontend through GitHub Actions.

## About

Welcome to KKaraoke, your personal web application designed to redefine your music experience.
Whether you're a karaoke
enthusiast,
KKaraoke is for you.

Engage with your favorite tunes in a whole new way!

KKaraoke offers an immersive online karaoke experience, allowing you to search
for any song on YouTube Music and remove the vocals in the background.

Enjoy singing along with high-quality instrumentals at the comfort of your home.

<br>

### Easy Deployment

You can run your own KKaraoke locally with
[![Docker Call](https://img.shields.io/badge/-Docker%20Image-blue?logo=docker&labelColor=white)](https://hub.docker.com/r/kwang1012/kkaraoke)
in just one command.

You can also speed up the music separation process by with GPU support.

<br>

### Open-Source and Free

KKaraoke is entirely free and open-source.

You can modify, distribute, and use it free of charge. I believe in the power of community
collaboration and encourage users to contribute to our source code, making KKaraoke better with
each update.

<br>

<!-- ### Support

- Show your support by giving a star to the GitHub repository [![GitHub stars](https://img.shields.io/github/stars/fabiogra/moseca.svg?style=social&label=Star)](https://github.com/fabiogra/moseca).
- If you have found an issue or have a suggestion to improve KKaraoke, you can open an [![GitHub issues](https://img.shields.io/github/issues/fabiogra/moseca.svg)](https://github.com/fabiogra/moseca/issues/new)
- Enjoy KKaraoke? [![Buymeacoffee](https://img.shields.io/badge/Buy%20me%20a%20coffee--yellow.svg?logo=buy-me-a-coffee&logoColor=orange&style=social)](https://www.buymeacoffee.com/fabiogra)

--- -->

---

## FAQs

### Can I run KKaraoke on my device?
KKaraoke is designed to be run on all devices. However, we highly recommend you to run KKaraoke on a device with the GPU access. KKaraoke also supports Apple GPUs with `torch.backends.mps`.

## Mac app

A native macOS app (SwiftUI) lives in [`macos/`](macos/README.md): the same library, rooms and queues as the web app, plus
any microphone, media keys, a menu bar item and songs downloaded for offline use. Build it with `xcodegen` and Xcode, or
make a DMG with `macos/scripts/release.sh`.

## Windows app

An Electron app in [`frontend/`](frontend/electron.js) wraps the web app: the same library, rooms and queues, plus media keys,
a tray icon (closing the window keeps the song playing) and a native title bar. On a Windows PC:

```bash
cd frontend
yarn install
set VITE_API_ADDR=api.kkaraoke.app   # PowerShell: $env:VITE_API_ADDR="api.kkaraoke.app"
yarn package-windows                 # frontend/dist/KKaraoke-Setup.exe
```

To ship an update, bump `version` in `frontend/package.json`, run `yarn package-windows`, then `yarn publish-windows`
(uploads the installer and `latest.yml` to `updates.kkaraoke.app/windows/`). Installed apps check at launch and every four
hours, download in the background and ask before restarting, or install when you quit.

Or run the **Windows app** workflow in GitHub Actions and download the installer from its artifacts. The installer is not
code-signed, so SmartScreen shows an "unknown publisher" warning the first time. `yarn build:electron && yarn electron`
runs it without packaging.


### Code signing policy

Free code signing for the Windows installer is provided by [SignPath.io](https://about.signpath.io/), with a certificate
from the [SignPath Foundation](https://signpath.org/). Only installers built by this repository's
[Windows app workflow](.github/workflows/windows.yml) from the source here are submitted for signing.

- **Author and approver:** [Kai-Siang Wang](https://github.com/kwang1012) (maintainer) approves every signing request.
- **Privacy:** the app sends no data to the signing service; it talks only to the KKaraoke backend you use and checks
  `updates.kkaraoke.app` for new versions.

## Disclaimer

KKaraoke is designed to work from copyrighted music for
legally permissible purposes, such as learning, practicing, research, or other non-commercial
activities that fall within the scope of fair use or exceptions to copyright. As a user, you are
responsible for ensuring that your use of separated audio tracks complies with the legal
requirements in your jurisdiction.

## License

[MIT](LICENSE) © Kai-Siang Wang.
