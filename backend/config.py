"""Application configuration constants."""

import os
from dotenv import load_dotenv

load_dotenv()

# All API/worker instances use the same Cloudflare D1 catalog. Never fall back to a local DB.
CLOUDFLARE_ACCOUNT_ID = os.getenv("CLOUDFLARE_ACCOUNT_ID", "")
CLOUDFLARE_API_TOKEN = os.getenv("CLOUDFLARE_API_TOKEN", "")
D1_DATABASE_ID = os.getenv("D1_DATABASE_ID", "")
# Durable outgoing uploads, separate from the disposable storage cache.
DATA_DIR = os.getenv("DATA_DIR", "data")

# Redis
REDIS_HOST = os.getenv("REDIS_HOST", "localhost")
REDIS_PORT = int(os.getenv("REDIS_PORT", 6379))

# The address other devices (a phone scanning the QR code) should use to reach this machine.
# Normally found automatically; set it when that guess is wrong, e.g. inside Docker.
SHARE_HOST = os.getenv("SHARE_HOST", "").strip()

# CORS: comma-separated origins, or "*" (default) to allow any
CORS_ORIGINS = [o.strip() for o in os.getenv("CORS_ORIGINS", "*").split(",") if o.strip()]

# Whisper model for songs no lyric provider has (faster-whisper name: tiny, base, small, medium, turbo...).
WHISPER_MODEL = os.getenv("WHISPER_MODEL", "small")

# Modal: run vocal separation on a cloud GPU instead of this machine. Deploy backend/modal_app.py
# first; Modal credentials come from `modal setup` or MODAL_TOKEN_ID / MODAL_TOKEN_SECRET.
# Off for now: the melody (piano roll and score) and the timing checks (language, script, plain-word timing, audio
# check) cost minutes of CPU per song and nothing depends on them. Set to 1 to bring them back.
MELODY_ENABLED = os.getenv("MELODY_ENABLED", "").strip().lower() in ("1", "true", "yes", "on")
LYRIC_CHECKS_ENABLED = os.getenv("LYRIC_CHECKS_ENABLED", "").strip().lower() in ("1", "true", "yes", "on")
USE_MODAL = os.getenv("USE_MODAL", "").strip().lower() in ("1", "true", "yes", "on")
MODAL_APP_NAME = os.getenv("MODAL_APP_NAME", "kkaraoke")

# Host sign-in (Supabase Auth). Off by default so local development needs no account; set
# AUTH_REQUIRED=1 in production. Hosts create jams, add songs outside a jam and use /admin.
AUTH_REQUIRED = os.getenv("AUTH_REQUIRED", "").strip().lower() in ("1", "true", "yes", "on")
SUPABASE_URL = os.getenv("SUPABASE_URL", "").strip().rstrip("/")
# Only for projects still on the legacy shared secret; new projects sign with asymmetric keys (JWKS).
SUPABASE_JWT_SECRET = os.getenv("SUPABASE_JWT_SECRET", "").strip()
# Server only: used to email account invitations after an access request is approved.
SUPABASE_SERVICE_ROLE_KEY = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "").strip()
PUBLIC_APP_URL = os.getenv("PUBLIC_APP_URL", "").strip().rstrip("/")
# Signs the tokens of TVs that were paired with a phone. Unset: derived from the server's own Supabase secret.
DEVICE_TOKEN_SECRET = os.getenv("DEVICE_TOKEN_SECRET", "").strip()
# Comma-separated emails allowed into /admin. Unset: any signed-in account is an admin (invite-only setups).
# Set it before enabling public sign-ups in Supabase, or every new account becomes an admin.
ADMIN_EMAILS = {e.strip().lower() for e in os.getenv("ADMIN_EMAILS", "").split(",") if e.strip()}

# yt-dlp: YouTube asks datacenter IPs to sign in. Give it a cookies.txt (Netscape format, from a
# signed-in browser; yt-dlp rewrites it, so it must be writable) and/or a proxy URL. In the proxy URL,
# {session} becomes a new random id per fetch, for providers that keep one IP per session id.
YTDLP_COOKIES_FILE = os.getenv("YTDLP_COOKIES_FILE", "").strip()
YTDLP_PROXY = os.getenv("YTDLP_PROXY", "").strip()
# Tried first when set (e.g. a Raspberry Pi on a home connection); YTDLP_PROXY is the fallback for when it is
# unreachable or a download through it fails. A fixed IP: no {session} needed.
YTDLP_PROXY_PRIMARY = os.getenv("YTDLP_PROXY_PRIMARY", "").strip()
# With a proxy, a download slower than this for DOWNLOAD_SLOW_FOR_S in a row, or longer than
# DOWNLOAD_MAX_S in all, is dropped and retried on another IP: a crawl holds up every song behind it.
DOWNLOAD_MIN_KIBPS = float(os.getenv("DOWNLOAD_MIN_KIBPS", "100"))
DOWNLOAD_SLOW_FOR_S = float(os.getenv("DOWNLOAD_SLOW_FOR_S", "20"))
DOWNLOAD_MAX_S = float(os.getenv("DOWNLOAD_MAX_S", "180"))

# Jam state
JAM_STATE_SYNC_INTERVAL = float(os.getenv("JAM_STATE_SYNC_INTERVAL", "1.0"))

# Cloudflare R2: durable store for processed data (lyrics, vocal/instrumental stems, MIDI).
# Leave unset to keep everything on local disk only. The endpoint is
# https://<account id>.r2.cloudflarestorage.com.
R2_ENDPOINT_URL = os.getenv("R2_ENDPOINT_URL", "")
R2_ACCESS_KEY_ID = os.getenv("R2_ACCESS_KEY_ID", "")
R2_SECRET_ACCESS_KEY = os.getenv("R2_SECRET_ACCESS_KEY", "")
R2_BUCKET = os.getenv("R2_BUCKET", "")
R2_SYNC_WORKERS = int(os.getenv("R2_SYNC_WORKERS", "8"))
# How much audio the local disk may hold as a cache of R2; the least recently played goes first. 0: no limit.
R2_CACHE_MAX_BYTES = int(float(os.getenv("R2_CACHE_MAX_GB", "5")) * 1024**3)

# Spicy Lyrics (word-by-word lyrics), looked up through Spotify's search. Both are optional:
# without them that provider is skipped. Keys: https://developers.spicylyrics.org, https://developer.spotify.com
SPICY_SECRET_KEY = os.getenv("SPICY_SECRET_KEY", "")
SPOTIFY_CLIENT_ID = os.getenv("SPOTIFY_CLIENT_ID", "")
SPOTIFY_SECRET = os.getenv("SPOTIFY_SECRET", "")
