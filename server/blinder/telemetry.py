"""OpenTelemetry tracing. Every process sends spans to the collector (-> Tempo -> Grafana).

When OTEL_EXPORTER_OTLP_ENDPOINT is not set (tests, CI) tracing is a no-op.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from typing import Any

from opentelemetry import trace
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor

_configured = False


def setup_tracing(service: str, endpoint: str | None) -> None:
    global _configured
    if _configured or not endpoint:
        return
    from opentelemetry.exporter.otlp.proto.grpc.trace_exporter import OTLPSpanExporter

    provider = TracerProvider(resource=Resource.create({"service.name": f"blinder-{service}"}))
    provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter(endpoint=endpoint, insecure=True)))
    trace.set_tracer_provider(provider)
    _configured = True


def tracer() -> trace.Tracer:
    return trace.get_tracer("blinder")


@contextmanager
def span(name: str, **attributes: Any) -> Iterator[trace.Span]:
    """`with span("ask.search", intent="read"):` — a traced block with simple attributes."""
    with tracer().start_as_current_span(name) as s:
        for key, value in attributes.items():
            if value is not None:
                s.set_attribute(key, value if isinstance(value, str | bool | int | float) else str(value))
        yield s
