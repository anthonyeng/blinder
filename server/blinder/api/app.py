"""The FastAPI application (`blinder api`)."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any

from fastapi import FastAPI, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

from blinder import usage
from blinder.api.events import EventHub, start_bridges
from blinder.api.routes import (
    accounts,
    admin,
    ask,
    auth,
    danger,
    describe,
    device,
    family,
    family_panel,
    features,
    frames,
    live,
    streaming,
    tts,
)
from blinder.api.services import Services, build_services
from blinder.ask.search import Retriever
from blinder.config import Settings, get_settings
from blinder.familypanel.jobs import family_panel_loop
from blinder.logs import get_logger, setup_logging
from blinder.telemetry import setup_tracing

log = get_logger(__name__)


async def _load_embedder(services: Services) -> None:
    """SigLIP 2 (text side) for search-by-meaning. Loaded in the background so the API is
    reachable at once; until it is ready, search simply runs without the meaning part."""
    from blinder.vision.siglip import SiglipEmbedder

    s = services.settings
    try:
        embedder = await asyncio.to_thread(SiglipEmbedder, s.siglip_model, s.yolo_device, s.models_dir / "hf")
    except Exception:
        log.exception("api.embedder_failed")
        return
    services.embedder = embedder
    if isinstance(services.retriever, Retriever):
        services.retriever.embedder = embedder
    services.embedder_ready.set()
    if services.vectors is not None:
        await services.vectors.ensure_collection(embedder.dim)
    log.info("api.embedder_ready", device=embedder.device, dim=embedder.dim)


def _start_retention(services: Services) -> None:
    """Hard rule 5 in one process: the cleanup job deletes frames after RETENTION_SECONDS."""
    from blinder.cleanup.retention import RetentionJob

    s = services.settings
    job = RetentionJob(s, services.db, services.images, services.vectors, services.bus)
    services.background.append(asyncio.create_task(job.loop()))


async def _start_lite_workers(services: Services) -> None:
    """Lite mode: run the three workers and the cleanup job inside this process."""
    from blinder.workers.kinds import EmbedWorker, ObjectWorker, OcrWorker

    s = services.settings
    await services.embedder_ready.wait()  # share one SigLIP model between search and the embed worker
    assert services.vectors is not None
    workers: list[Any] = [
        EmbedWorker(s, services.db, services.images, services.bus, services.vectors, services.embedder)
    ]
    workers.append(ObjectWorker(s, services.db, services.images, services.bus))
    try:
        import paddleocr  # noqa: F401

        workers.append(OcrWorker(s, services.db, services.images, services.bus))
    except ImportError:
        log.warning("lite.ocr_unavailable", hint="install the ocr extra (uv sync --extra ocr)")
    services.lite_workers = workers
    for worker in workers:
        services.background.append(asyncio.create_task(worker.run()))
    _start_retention(services)


async def _tick_ingest(services: Services) -> None:
    """Close frame-picker slots for HTTP-uploaded frames even when no new frame arrives."""
    while True:
        await asyncio.sleep(0.25)
        try:
            await services.ingest.tick(source="http")
        except Exception:
            log.exception("api.ingest_tick_failed")


def warms_voice_at_start(settings: Settings, tts_on: bool) -> bool:
    """Record the fixed phrases at start (full mode). Not in cloud mode: Render wipes the disk at
    every deploy, so it would spend the free plan's characters again each time."""
    return tts_on and settings.mode != "cloud"


def create_app(settings: Settings | None = None, services: Services | None = None) -> FastAPI:
    settings = settings or get_settings()
    # Also here (not only in the CLI): `--reload` runs the app in a fresh child process.
    setup_logging("api", settings.log_level)
    setup_tracing("api", settings.otel_exporter_otlp_endpoint)

    @asynccontextmanager
    async def lifespan(app: FastAPI) -> AsyncIterator[None]:
        svc = services or build_services(settings)
        usage.configure(svc.db, svc.settings)  # AI cost rows (admin panel) go to this database
        app.state.services = svc
        app.state.hub = EventHub()
        await svc.bus.start()
        await svc.images.ensure_ready()
        if settings.dashboard_password.get_secret_value() in ("", "change-me"):
            log.warning("api.default_dashboard_password", hint="run `make env` or set DASHBOARD_PASSWORD")
        bridges = start_bridges(svc, app.state.hub)
        svc.background.append(asyncio.create_task(_tick_ingest(svc)))
        if services is None:  # real run (tests inject their own services)
            if not settings.models_off:  # cloud mode loads no model: frames are picked by time
                svc.background.append(asyncio.create_task(_load_embedder(svc)))
            # Family panel: "phone offline" notices and the evening summaries (blinder/familypanel/jobs.py)
            svc.background.append(
                asyncio.create_task(family_panel_loop(svc.db, svc.llm, settings.claude_model_main))
            )
            if warms_voice_at_start(settings, svc.pipeline.tts_on):
                svc.background.append(asyncio.create_task(svc.tts.warm_cache()))
            if settings.models_off:
                _start_retention(svc)  # no OCR/objects/embed workers in cloud mode
            elif settings.is_lite:
                svc.background.append(asyncio.create_task(_start_lite_workers(svc)))
        log.info(
            "api.started",
            mode=settings.mode,
            stream=settings.stream_mode,  # cloud mode: "livekit+http" with LiveKit Cloud, else "http"
            tts=svc.pipeline.tts_on,
            claude=svc.llm.available,
        )
        # Live video breaks silently when this address is stale (the Mac changed Wi-Fi networks).
        note = settings.public_host_note
        (log.warning if note["how"] in ("stale", "tailscale-missing") else log.info)(
            "api.public_host", livekit_url=settings.livekit_url_for_clients, **note
        )
        try:
            yield
        finally:
            for task in [*bridges, *svc.background]:
                task.cancel()
            await asyncio.gather(*bridges, *svc.background, return_exceptions=True)
            await svc.bus.stop()
            await svc.tts.close()
            await usage.drain()
            usage.configure(None)
            if svc.vectors is not None:
                await svc.vectors.close()
            await svc.db.close()

    app = FastAPI(
        title="Blinder API",
        version="0.1.0",
        description="An AI that describes the world out loud. Contract: docs/API.md",
        lifespan=lifespan,
    )
    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origins,
        allow_credentials=True,
        allow_methods=["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
        allow_headers=["Authorization", "Content-Type"],
    )

    @app.middleware("http")
    async def security_headers(request: Request, call_next: Any) -> Response:
        response: Response = await call_next(request)
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("X-Frame-Options", "DENY")
        response.headers.setdefault("Referrer-Policy", "no-referrer")
        return response

    for module in (
        auth,
        accounts,
        family,
        danger,
        streaming,
        frames,
        ask,
        describe,
        live,
        tts,
        admin,
        features,
        device,
        family_panel,
    ):
        app.include_router(module.router)

    @app.get("/healthz", include_in_schema=False)
    async def healthz() -> dict[str, str]:
        return {"status": "ok"}

    @app.get("/readyz", include_in_schema=False)
    async def readyz(request: Request, response: Response) -> dict[str, Any]:
        svc: Services = request.app.state.services
        checks = {
            "db": await svc.db.ping(),
            "qdrant": await svc.vectors.ping() if svc.vectors is not None else True,
            "storage": await svc.images.ping(),
            "bus": await svc.bus.ping(),
        }
        ok = all(checks.values())
        if not ok:
            response.status_code = 503
        return {"status": "ok" if ok else "degraded", "checks": checks, "embedder": svc.embedder is not None}

    @app.get("/metrics", include_in_schema=False)
    async def metrics() -> Response:
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    if settings.otel_exporter_otlp_endpoint:
        from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor

        FastAPIInstrumentor.instrument_app(app, excluded_urls="healthz,readyz,metrics")

    return app
