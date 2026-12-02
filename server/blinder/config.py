"""All server settings, read from environment variables (and the repo's .env file).

One `Settings` object is shared by every process (API, ingest, workers, cleanup).
Secrets are `SecretStr` so they never appear in logs or reprs.
"""

from __future__ import annotations

import ipaddress
import platform
import re
import shutil
import socket
import subprocess
from functools import lru_cache
from pathlib import Path
from typing import Literal
from urllib.parse import quote

from pydantic import AliasChoices, Field, PrivateAttr, SecretStr, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

# server/blinder/config.py -> repo root is two levels above the package
REPO_ROOT = Path(__file__).resolve().parents[2]
SHARED_DIR = REPO_ROOT / "shared"

Language = Literal["en", "fr", "ar"]
LANGUAGES: tuple[Language, ...] = ("en", "fr", "ar")

# The local LiveKit server's defaults (docker-compose, `make up`): not a hosted LiveKit.
LIVEKIT_LOCAL_URL = "ws://localhost:7880"
LIVEKIT_LOCAL_KEY = "blinder"


def current_lan_ip() -> str:
    """This machine's current network address: the Mac's Wi-Fi (en0, then en1), else the address
    of the default route, else 127.0.0.1."""
    if platform.system() == "Darwin":
        for interface in ("en0", "en1"):
            try:
                out = subprocess.run(  # noqa: S603 - fixed arguments
                    ["/usr/sbin/ipconfig", "getifaddr", interface], capture_output=True, text=True, timeout=2
                ).stdout.strip()
            except (OSError, subprocess.SubprocessError):
                out = ""
            if out:
                return out
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.connect(("192.0.2.1", 9))  # no packet is sent: this only picks the outgoing interface
            address: str = sock.getsockname()[0]
            return address
    except OSError:
        return "127.0.0.1"


def _is_local_address(host: str) -> bool:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind((host, 0))  # only succeeds for an address this machine has
        return True
    except OSError:
        return False


def _in_container() -> bool:
    return Path("/.dockerenv").exists()


def tailscale_ip() -> str | None:
    """This machine's Tailscale IPv4 address (`tailscale ip -4`), or None when Tailscale is not
    installed or not running."""
    exe = shutil.which("tailscale")
    if exe is None:
        return None
    try:
        out = subprocess.run([exe, "ip", "-4"], capture_output=True, text=True, timeout=3, check=False)  # noqa: S603
    except (OSError, subprocess.SubprocessError):
        return None
    first = out.stdout.strip().splitlines()[0] if out.returncode == 0 and out.stdout.strip() else ""
    try:
        return str(ipaddress.IPv4Address(first))
    except ValueError:
        return None


def resolve_public_host(value: str) -> tuple[str, str]:
    """(address, how): `auto`/empty -> the current address ("auto"); an IPv4 address this machine
    no longer has -> the current address ("stale", the Mac changed Wi-Fi networks); anything else
    as configured ("configured"). Inside a container the Mac's addresses are invisible, so there
    only `auto` is resolved (`make up` passes the resolved address; scripts/public-host.sh)."""
    value = value.strip()
    if value.lower() in ("", "auto"):
        return current_lan_ip(), "auto"
    if value.lower() == "tailscale":
        # A phone with Tailscale on reaches the API and live video from any network (one user, no
        # cloud). Not running -> the current Wi-Fi address, so the system still starts.
        ts = tailscale_ip()
        return (ts, "tailscale") if ts else (current_lan_ip(), "tailscale-missing")
    try:
        ip = ipaddress.IPv4Address(value)
    except ValueError:
        return value, "configured"  # a host name, e.g. the AWS domain
    if ip.is_loopback or ip.is_unspecified or _in_container() or _is_local_address(value):
        return value, "configured"
    return current_lan_ip(), "stale"


def asyncpg_url(url: str) -> str:
    """A database URL for SQLAlchemy + asyncpg. Render (and Heroku) hand out `postgres://` or
    `postgresql://` URLs, sometimes with libpq's `sslmode=`, which asyncpg calls `ssl=`."""
    for prefix in ("postgres://", "postgresql://"):
        if url.startswith(prefix):
            url = "postgresql+asyncpg://" + url[len(prefix) :]
            break
    if url.startswith("postgresql+asyncpg://") and "sslmode=" in url:
        url = re.sub(r"([?&])sslmode=", r"\1ssl=", url)
    return url


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=REPO_ROOT / ".env",
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
        populate_by_name=True,  # Settings(mode="lite") works as well as BLINDER_MODE=lite
    )

    # ------------------------------------------------------------------ mode
    # full = separate processes (Kafka, Qdrant, MinIO, LiveKit); lite = one process with the models;
    # cloud = one process WITHOUT models (Render's free plan: 512 MB, 0.1 CPU, no UDP): no SigLIP,
    # YOLO, OCR, Qdrant, Kafka, LiveKit or ElevenLabs, and Claude reads the frames itself.
    mode: Literal["full", "lite", "cloud"] = Field(
        "full", validation_alias=AliasChoices("BLINDER_MODE", "MODE")
    )
    # The address phones reach this machine at (LiveKit URL in /api/config). `auto` = the current
    # Wi-Fi address at start; a stale IPv4 address is replaced the same way (resolve_public_host).
    public_host: str = "127.0.0.1"
    _public_host_how: str = PrivateAttr("configured")
    _public_host_configured: str = PrivateAttr("")
    api_port: int = 8000
    metrics_port: int = 0  # 0 = no separate metrics server (the API serves /metrics itself)

    # ------------------------------------------------------------------ secrets
    anthropic_api_key: SecretStr | None = None
    elevenlabs_api_key: SecretStr | None = None
    elevenlabs_voice_id: str = "JBFqnCBsd6RMkjVDRZzb"
    elevenlabs_model_id: str = "eleven_flash_v2_5"
    elevenlabs_stt_model_id: str = "scribe_v1"
    # The voice style (ElevenLabs voice_settings): the "warm and natural" preset chosen 12-01.
    elevenlabs_stability: float = 0.45
    elevenlabs_similarity: float = 0.8
    elevenlabs_style: float = 0.25
    elevenlabs_speed: float = 1.0
    elevenlabs_speaker_boost: bool = True
    # POST /api/tts/say (every line the phone says in the server's voice), per account: requests a
    # minute, and NEW characters an hour (lines already recorded cost nothing and are not counted).
    # Over the character budget the phone hears 503 "voice_budget" and speaks with its own voice,
    # so one long document cannot use up the free plan's 10,000 characters. 0 = no character cap.
    tts_say_per_minute: int = 60
    tts_say_chars_per_hour: int = 4000
    dashboard_password: SecretStr = SecretStr("change-me")
    session_secret: SecretStr = SecretStr("dev-session-secret-change-me")
    cookie_secure: bool = False  # True when the dashboard is served over HTTPS
    # Sign in with Apple: the iPhone app's bundle ID(s), comma-separated. Empty = Apple sign-in off.
    apple_audience: str = ""

    # ------------------------------------------------------------------ LiveKit
    # Cloud mode with LiveKit Cloud: LIVEKIT_URL=wss://<project>.livekit.cloud plus that project's
    # LIVEKIT_API_KEY / LIVEKIT_API_SECRET. The API then only signs tokens (`livekit_cloud`).
    livekit_url: str = LIVEKIT_LOCAL_URL
    livekit_public_url: str | None = None  # what the phone and browser use; default ws://PUBLIC_HOST:7880
    livekit_api_key: str = LIVEKIT_LOCAL_KEY
    livekit_api_secret: SecretStr = SecretStr("change-me-at-least-32-characters-long-secret")
    livekit_room: str = "blinder"

    # ------------------------------------------------------------------ Claude
    claude_model_main: str = "claude-sonnet-5-5"
    claude_model_fast: str = "claude-haiku-5-5"
    claude_model_hard: str = "claude-opus-5-5"
    escalate_margin: float = 0.05
    llm_timeout_seconds: float = 12.0
    llm_first_token_timeout_seconds: float = 6.0
    # Server-side refusal fallback (beta). Harmless for scene descriptions; on by default.
    claude_refusal_fallback: bool = True
    # Person mode: answers from a warm companion (the person's name now and then, "take care"),
    # chat questions answered without frames, and the last turns of the conversation as context.
    # The admin switch "personMode" can turn it off per account (or for everyone).
    person_mode: bool = True

    # ------------------------------------------------------------------ AI cost (admin panel)
    # USD per million tokens, used by blinder/usage.py to price every Claude/Gemini call it logs
    # (ai_usage). Cache writes are the 5-minute TTL (1.25 x input). Override with AI_PRICES='{...}'.
    ai_prices: dict[str, dict[str, float]] = Field(
        default_factory=lambda: {
            "claude-sonnet-5-5": {"input": 2.00, "output": 10.00, "cache_read": 0.10, "cache_write": 2.50},
            "claude-opus-5-5": {"input": 4.00, "output": 20.00, "cache_read": 0.20, "cache_write": 5.00},
            "claude-haiku-5-5": {"input": 0.10, "output": 0.50, "cache_read": 0.01, "cache_write": 0.125},
            # Gemini only labels training photos offline (models/everyday); listed for completeness.
            "gemini-2.5-flash": {"input": 0.30, "output": 2.50, "cache_read": 0.075, "cache_write": 0.30},
        }
    )
    # ElevenLabs free plan: 10,000 characters a month and no charge. The key has no user_read
    # permission, so the admin panel counts the characters it sent itself (never GET /v1/user).
    elevenlabs_monthly_characters: int = 10_000
    elevenlabs_usd_per_1k_characters: float = 0.0

    # ------------------------------------------------------------------ privacy
    retention_seconds: int = 600
    cleanup_interval_seconds: int = 30
    question_retention_days: int = 30
    danger_alert_retention_days: int = 30  # danger alerts (with GPS); their snapshots go after 7 days

    # ------------------------------------------------------------------ retrieval
    confidence_threshold: float = 0.20  # calibrated by tests/report/make_report.py (results.md)
    max_kept_fps: float = 1.0
    heartbeat_keep_seconds: float = 5.0  # keep a fresh frame this often even if the scene did not change
    ingest_sample_fps: float = 5.0  # how many frames/s the ingest looks at (the picker keeps <= max_kept_fps)

    # ------------------------------------------------------------------ item detection
    # Claude's "what's around" for the family dashboard: how often, per watched account.
    scene_interval_seconds: float = 5.0
    # Claude live verifier (blinder verify): checks the phone's boxes against the video every
    # VERIFY_INTERVAL_SECONDS per streaming phone, under a hard hourly budget.
    verify_model: str = "claude-haiku-5-5"
    verify_interval_seconds: float = 2.0
    verify_max_usd_per_hour: float = 2.0
    verify_watched_only: bool = False  # True: only while a dashboard is in the LiveKit room
    # Also keep the (face-blurred, downscaled) frame next to a correction, for fine-tuning.
    # Off by default: everything else of the camera is deleted after RETENTION_SECONDS.
    verify_save_frames: bool = False

    # ------------------------------------------------------------------ storage
    database_url: str = "postgresql+asyncpg://blinder:blinder@localhost:55435/blinder"
    # On AWS the database comes in parts (the password is injected from Secrets Manager); when
    # DB_HOST is set, database_url is built from them (see _database_from_parts).
    db_host: str | None = None
    db_port: int = 5432
    db_name: str = "blinder"
    db_user: str = "blinder"
    db_password: SecretStr | None = None
    db_ssl: Literal["disable", "require"] = "disable"
    qdrant_url: str | None = "http://localhost:6333"
    qdrant_api_key: SecretStr | None = None  # only for a hosted Qdrant (Qdrant Cloud)
    storage_backend: Literal["s3", "local"] = "s3"
    s3_endpoint: str = "http://localhost:9000"
    s3_bucket: str = "frames"
    s3_region: str | None = None  # e.g. eu-central-1 on AWS
    # "static" = access key + secret (MinIO); "iam" = the AWS role of the container (no keys anywhere)
    s3_credentials: Literal["static", "iam"] = "static"
    s3_access_key: str = Field("blinder", validation_alias=AliasChoices("S3_ACCESS_KEY", "MINIO_ROOT_USER"))
    s3_secret_key: SecretStr = Field(
        SecretStr("change-me-minio-secret"),
        validation_alias=AliasChoices("S3_SECRET_KEY", "MINIO_ROOT_PASSWORD"),
    )
    data_dir: Path = Field(REPO_ROOT / ".data", validation_alias=AliasChoices("BLINDER_DATA_DIR", "DATA_DIR"))

    # ------------------------------------------------------------------ messaging
    kafka_bootstrap: str = "localhost:19092"
    kafka_security_protocol: Literal["PLAINTEXT", "SSL"] = "PLAINTEXT"  # SSL on Amazon MSK
    kafka_replication_factor: int = 1  # 2 on a 2-broker MSK cluster

    # ------------------------------------------------------------------ models
    models_dir: Path = Field(
        REPO_ROOT / "models" / "weights", validation_alias=AliasChoices("BLINDER_MODELS_DIR", "MODELS_DIR")
    )
    siglip_model: str = "google/siglip2-base-patch16-256"
    yolo_model: str = "yolo11n.pt"
    door_model: Path = REPO_ROOT / "models" / "door-yolo" / "export" / "door-yolo.pt"
    # Open Images detector cut to the 80 "Everyday" classes (stairs, door, bench, traffic sign ...;
    # models/everyday/make_init.py). Only the init weights: the fine-tuned ones were trained on
    # Open Images validation photos, which the synthetic test set is built from. Optional.
    everyday_model: Path = REPO_ROOT / "models" / "everyday" / "weights" / "yolov8m-oiv7-everyday-init.pt"
    yolo_device: str = "auto"  # auto | cpu | mps | cuda
    yolo_tensorrt: bool = False
    object_min_confidence: float = 0.35
    # The server's face guard leaves a face alone when the general YOLO sees it is a dog's or a cat's
    # (and no person is there); off = every face YuNet finds is blurred (blinder/vision/faces.py).
    face_guard_animals: bool = True
    ocr_min_confidence: float = 0.5

    # ------------------------------------------------------------------ observability
    otel_exporter_otlp_endpoint: str | None = None
    log_level: str = "INFO"
    dashboard_origins: str = "http://localhost:3000,http://127.0.0.1:3000"

    @field_validator("livekit_public_url", mode="after")
    @classmethod
    def _empty_to_none(cls, v: str | None) -> str | None:
        return v or None

    @field_validator("anthropic_api_key", "elevenlabs_api_key", "qdrant_api_key", "db_password", mode="after")
    @classmethod
    def _empty_secret_to_none(cls, v: SecretStr | None) -> SecretStr | None:
        # An empty key (e.g. an unset field of the AWS secret) means "not configured".
        return v if v is not None and v.get_secret_value().strip() else None

    @model_validator(mode="after")
    def _resolve_public_host(self) -> Settings:
        configured = self.public_host
        self.public_host, self._public_host_how = resolve_public_host(configured)
        self._public_host_configured = configured
        return self

    @property
    def public_host_note(self) -> dict[str, str]:
        """How PUBLIC_HOST was chosen, for the start-up log line."""
        return {
            "public_host": self.public_host,
            "how": self._public_host_how,
            "configured": self._public_host_configured,
        }

    @field_validator("database_url", mode="after")
    @classmethod
    def _asyncpg_url(cls, v: str) -> str:
        return asyncpg_url(v)

    @model_validator(mode="after")
    def _cloud_has_no_models(self) -> Settings:
        """Cloud mode never loads a model, whatever else the env says: every face found is blurred
        (the dog/cat check of the face guard needs YOLO). The ElevenLabs voice stays on when
        ELEVENLABS_API_KEY is set (an HTTP call, no model); without it the phone speaks itself."""
        if self.mode == "cloud":
            self.face_guard_animals = False
            self.qdrant_url = None
        return self

    @model_validator(mode="after")
    def _database_from_parts(self) -> Settings:
        if self.db_host:
            password = self.db_password.get_secret_value() if self.db_password else ""
            self.database_url = (
                f"postgresql+asyncpg://{quote(self.db_user, safe='')}:{quote(password, safe='')}"
                f"@{self.db_host}:{self.db_port}/{self.db_name}"
                + ("?ssl=require" if self.db_ssl == "require" else "")
            )
        return self

    # ------------------------------------------------------------------ derived
    @property
    def is_lite(self) -> bool:
        """One process (lite or cloud): in-process bus, images on disk, frames over HTTP, no LiveKit."""
        return self.mode in ("lite", "cloud")

    @property
    def models_off(self) -> bool:
        """Cloud mode: no SigLIP, YOLO, OCR or Qdrant. Frames are picked by time (blinder/ask/timepick.py)."""
        return self.mode == "cloud"

    @property
    def livekit_cloud(self) -> bool:
        """Cloud mode with a hosted LiveKit (LiveKit Cloud): LIVEKIT_URL and LIVEKIT_API_KEY set away
        from the local defaults, and a LIVEKIT_API_SECRET. The API only signs tokens for it: no
        server-side reader joins a room (no ingest, Claude verifier or HLS bridge in cloud mode)."""
        url = self.livekit_url.strip()
        return (
            self.mode == "cloud"
            and url.startswith(("wss://", "ws://"))
            and url.rstrip("/") != LIVEKIT_LOCAL_URL
            and self.livekit_api_key.strip() not in ("", LIVEKIT_LOCAL_KEY)
            and bool(self.livekit_api_secret.get_secret_value().strip())
        )

    @property
    def stream_mode(self) -> Literal["livekit", "http", "livekit+http"]:
        """What the phone does with its camera (/api/config `stream`, docs/API.md): full mode
        publishes to LiveKit; lite mode, and cloud mode without LiveKit Cloud, upload frames over
        HTTP; cloud mode with LiveKit Cloud does both (video for the website, frames for answers)."""
        if not self.is_lite:
            return "livekit"
        return "livekit+http" if self.livekit_cloud else "http"

    @property
    def live_video(self) -> bool:
        """Viewers (team and family) can watch the phone's live video: there is a LiveKit to join."""
        return self.stream_mode != "http"

    @property
    def hls_available(self) -> bool:
        """The LL-HLS replay/backup player (MediaMTX fed by the HLS bridge): full mode only."""
        return not self.is_lite

    @property
    def livekit_url_for_clients(self) -> str:
        if self.livekit_cloud:
            return self.livekit_public_url or self.livekit_url.strip()
        return self.livekit_public_url or f"ws://{self.public_host}:7880"

    @property
    def server_url_for_clients(self) -> str:
        return f"http://{self.public_host}:{self.api_port}"

    @property
    def apple_audiences(self) -> list[str]:
        return [a.strip() for a in self.apple_audience.split(",") if a.strip()]

    @property
    def cors_origins(self) -> list[str]:
        origins = [o.strip() for o in self.dashboard_origins.split(",") if o.strip()]
        origins.append(f"http://{self.public_host}:3000")
        return sorted(set(origins))

    @property
    def tts_enabled(self) -> bool:
        # Lite mode is "Claude only": the phone speaks with its own offline voice. Cloud mode
        # speaks with ElevenLabs when a key is set (fixed phrases recorded on first use, not at start).
        return self.elevenlabs_api_key is not None and self.mode != "lite"

    @property
    def effective_storage_backend(self) -> Literal["s3", "local"]:
        return "local" if self.is_lite else self.storage_backend

    @property
    def effective_qdrant_url(self) -> str | None:
        # None = embedded Qdrant on disk (lite mode)
        return None if self.is_lite else self.qdrant_url


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    return Settings()
