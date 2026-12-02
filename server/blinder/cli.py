"""The `blinder` command: one entry point for every server process.

blinder api [--migrate] [--reload]     FastAPI (+ workers and cleanup in lite mode)
blinder ingest                         LiveKit subscriber + OpenCV frame picker
blinder verify                         Claude checks the phones' detection boxes live
blinder worker ocr|objects|embed       one model worker
blinder cleanup [--loop] [--all]       retention job
blinder migrate                        apply database migrations
blinder models                         download model weights ahead of time
"""

from __future__ import annotations

import argparse
import asyncio
import os
import sys
from collections.abc import Awaitable, Callable
from pathlib import Path

from blinder.config import get_settings
from blinder.logs import get_logger, setup_logging
from blinder.metrics import serve_metrics
from blinder.telemetry import setup_tracing

SERVER_DIR = Path(__file__).resolve().parents[1]
METRICS_PORTS = {"ingest": 9101, "ocr": 9102, "objects": 9103, "embed": 9104, "cleanup": 9105, "verify": 9106}


def _model_env() -> None:
    """Where third-party libraries keep their weights (shared host/Docker folder)."""
    settings = get_settings()
    os.environ.setdefault("HF_HOME", str(settings.models_dir / "hf"))
    os.environ.setdefault("YOLO_CONFIG_DIR", str(settings.models_dir / "ultralytics"))
    os.environ.setdefault("PADDLE_PDX_CACHE_HOME", str(settings.models_dir / "paddlex"))
    # bcebos.com (Paddle's default model host) is blocked on some networks; Hugging Face is not
    os.environ.setdefault("PADDLE_PDX_MODEL_SOURCE", "huggingface")
    os.environ.setdefault("PADDLE_PDX_DISABLE_MODEL_SOURCE_CHECK", "True")


def migrate() -> None:
    from alembic.config import Config

    from alembic import command

    config = Config(str(SERVER_DIR / "alembic.ini"))
    config.set_main_option("script_location", str(SERVER_DIR / "alembic"))
    command.upgrade(config, "head")


def run_api(args: argparse.Namespace) -> None:
    import uvicorn

    settings = get_settings()
    if args.migrate:
        migrate()
    uvicorn.run(
        "blinder.api.app:create_app",
        factory=True,
        host=args.host,
        port=args.port or settings.api_port,
        reload=args.reload,
        reload_dirs=[str(SERVER_DIR / "blinder")] if args.reload else None,
        log_config=None,
        proxy_headers=True,
        timeout_graceful_shutdown=5,
    )


async def tick_forever(tick: Callable[[], Awaitable[None]], every: float = 0.25) -> None:
    """Call the ingest's `tick` every `every` seconds, for ever. An exception is logged and the
    next tick still runs: it runs inside the ingest's asyncio.gather, so letting it escape
    would stop the whole ingest (LiveKit subscriber and heartbeat too) over one failed save."""
    log = get_logger("ingest")
    while True:
        await asyncio.sleep(every)
        try:
            await tick()
        except Exception:
            log.exception("ingest.tick_failed")


async def run_ingest() -> None:
    from blinder.bus import create_bus
    from blinder.db.session import Database
    from blinder.ingest.livekit_source import LiveKitSource
    from blinder.ingest.service import IngestService
    from blinder.storage.images import create_image_store
    from blinder.vision.faces import FaceBlurrer

    settings = get_settings()
    db = Database(settings.database_url, pool_size=5)
    images = create_image_store(settings)
    await images.ensure_ready()
    bus = create_bus(settings)
    await bus.start()
    ingest = IngestService(settings, db, images, bus, FaceBlurrer.for_server(settings))
    source = LiveKitSource(settings, ingest, db)

    async def heartbeat() -> None:
        while True:
            try:
                await db.heartbeat("ingest", source.status())
            except Exception:
                get_logger("ingest").warning("ingest.heartbeat_failed")
            await asyncio.sleep(2)

    try:
        await asyncio.gather(source.run(), tick_forever(ingest.tick), heartbeat())
    finally:
        await bus.stop()
        await db.close()


async def run_worker(kind: str) -> None:
    from blinder.bus import create_bus
    from blinder.db.session import Database
    from blinder.storage.images import create_image_store
    from blinder.storage.vectors import create_vector_store
    from blinder.workers.base import FrameWorker
    from blinder.workers.kinds import EmbedWorker, ObjectWorker, OcrWorker

    settings = get_settings()
    db = Database(settings.database_url, pool_size=5)
    images = create_image_store(settings)
    bus = create_bus(settings)
    await bus.start()
    worker: FrameWorker
    if kind == "ocr":
        worker = OcrWorker(settings, db, images, bus)
    elif kind == "objects":
        worker = ObjectWorker(settings, db, images, bus)
    else:
        vectors = create_vector_store(settings)
        worker = EmbedWorker(settings, db, images, bus, vectors)
    try:
        await worker.run()
    finally:
        await bus.stop()
        await db.close()


async def run_cleanup(loop: bool, delete_all: bool) -> None:
    from blinder.bus import create_bus
    from blinder.cleanup.retention import RetentionJob
    from blinder.db.session import Database
    from blinder.storage.images import create_image_store
    from blinder.storage.vectors import create_vector_store

    settings = get_settings()
    db = Database(settings.database_url, pool_size=2)
    images = create_image_store(settings)
    vectors = create_vector_store(settings)
    bus = create_bus(settings)
    await bus.start()
    job = RetentionJob(settings, db, images, vectors, bus)
    try:
        if loop:
            await job.loop()
        else:
            deleted = await job.run_once(delete_all=delete_all)
            print(f"deleted {deleted} frames")
    finally:
        await bus.stop()
        await vectors.close()
        await db.close()


def download_models() -> None:
    """Fetch every model once so the first frame/question is not slow (and works offline)."""
    from blinder.vision.ocr import OcrEngine
    from blinder.vision.siglip import SiglipEmbedder
    from blinder.vision.yolo import ensure_weights

    settings = get_settings()
    print("SigLIP 2 ...", flush=True)
    embedder = SiglipEmbedder(settings.siglip_model, "cpu", settings.models_dir / "hf")
    print(f"  ok, {embedder.dim}-d", flush=True)
    print("YOLO ...", flush=True)
    print("  ok,", ensure_weights(settings.yolo_model, settings.models_dir / "yolo"), flush=True)
    try:
        print("PaddleOCR (det + latin + arabic) ...", flush=True)
        OcrEngine()
        print("  ok", flush=True)
    except ImportError:
        print("  skipped: PaddleOCR not installed in this environment (ocr extra)")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(prog="blinder", description="Blinder server processes")
    sub = parser.add_subparsers(dest="command", required=True)
    api = sub.add_parser("api", help="run the HTTP API")
    api.add_argument("--migrate", action="store_true", help="apply migrations first")
    api.add_argument("--reload", action="store_true", help="auto-reload on code changes (dev)")
    api.add_argument("--host", default="0.0.0.0")  # noqa: S104 - the phone on the LAN must reach it
    api.add_argument("--port", type=int, default=0)
    sub.add_parser("ingest", help="pull the phone's video from LiveKit and pick frames")
    sub.add_parser("verify", help="Claude checks the phones' detection boxes against the live video")
    worker = sub.add_parser("worker", help="run one model worker")
    worker.add_argument("kind", choices=["ocr", "objects", "embed"])
    cleanup = sub.add_parser("cleanup", help="delete frames older than the retention window")
    cleanup.add_argument("--loop", action="store_true", help="keep running every CLEANUP_INTERVAL_SECONDS")
    cleanup.add_argument("--all", action="store_true", help="delete ALL frames now")
    sub.add_parser("migrate", help="apply database migrations")
    sub.add_parser("models", help="download model weights")
    args = parser.parse_args(argv)

    settings = get_settings()
    _model_env()
    service = {"worker": f"worker-{getattr(args, 'kind', '')}"}.get(args.command, args.command)
    setup_logging(service, settings.log_level)
    setup_tracing(service, settings.otel_exporter_otlp_endpoint)

    if args.command == "api":
        run_api(args)
    elif args.command == "ingest":
        serve_metrics(METRICS_PORTS["ingest"])
        asyncio.run(run_ingest())
    elif args.command == "verify":
        from blinder.verify.service import run_verify

        serve_metrics(METRICS_PORTS["verify"])
        asyncio.run(run_verify(settings))
    elif args.command == "worker":
        serve_metrics(METRICS_PORTS[args.kind])
        asyncio.run(run_worker(args.kind))
    elif args.command == "cleanup":
        if args.loop:
            serve_metrics(METRICS_PORTS["cleanup"])
        asyncio.run(run_cleanup(args.loop, args.all))
    elif args.command == "migrate":
        migrate()
    elif args.command == "models":
        download_models()
    else:  # pragma: no cover
        parser.print_help()
        sys.exit(2)


if __name__ == "__main__":
    main()
