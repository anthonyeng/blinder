"""All server settings, read from environment variables (and the repo's .env file).

One `Settings` object is shared by every process (API, ingest, workers, cleanup).
Secrets are `SecretStr` so they never appear in logs or reprs.
"""

from __future__ import annotations

from functools import lru_cache
from pathlib import Path
from typing import Literal
from urllib.parse import quote

from pydantic import AliasChoices, Field, SecretStr, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

# server/blinder/config.py -> repo root is two levels above the package
REPO_ROOT = Path(__file__).resolve().parents[2]
SHARED_DIR = REPO_ROOT / "shared"

Language = Literal["en", "fr", "ar"]
LANGUAGES: tuple[Language, ...] = ("en", "fr", "ar")


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=REPO_ROOT / ".env",
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
        populate_by_name=True,  # Settings(mode="lite") works as well as BLINDER_MODE=lite
    )

    # ------------------------------------------------------------------ mode
    mode: Literal["full", "lite"] = Field("full", validation_alias=AliasChoices("BLINDER_MODE", "MODE"))
    public_host: str = "127.0.0.1"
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
    dashboard_password: SecretStr = SecretStr("change-me")
    session_secret: SecretStr = SecretStr("dev-session-secret-change-me")
    cookie_secure: bool = False  # True when the dashboard is served over HTTPS
    # Sign in with Apple: the iPhone app's bundle ID(s), comma-separated. Empty = Apple sign-in off.
    apple_audience: str = ""

    # ------------------------------------------------------------------ LiveKit
    livekit_url: str = "ws://localhost:7880"
    livekit_public_url: str | None = None  # what the phone and browser use; default ws://PUBLIC_HOST:7880
    livekit_api_key: str = "blinder"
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

    # ------------------------------------------------------------------ privacy
    retention_seconds: int = 600
    cleanup_interval_seconds: int = 30
    question_retention_days: int = 30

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
        return self.mode == "lite"

    @property
    def livekit_url_for_clients(self) -> str:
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
        # Lite mode is "Claude only": the phone speaks with its own offline voice.
        return self.elevenlabs_api_key is not None and not self.is_lite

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
