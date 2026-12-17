"""Optional OpenTelemetry -> ADOT collector sidecar -> AWS X-Ray.

Enabled with OTEL_ENABLED=true (Terraform ``enable_xray``), which also adds the
``aws-otel-collector`` sidecar listening on localhost:4318. Requires the
``otel`` extra (installed in the container image).
"""

from __future__ import annotations

import logging

log = logging.getLogger(__name__)


def setup_tracing(app, service_name: str) -> bool:
    try:
        from opentelemetry import trace
        from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
        from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
        from opentelemetry.sdk.extension.aws.trace import AwsXRayIdGenerator
        from opentelemetry.sdk.resources import Resource
        from opentelemetry.sdk.trace import TracerProvider
        from opentelemetry.sdk.trace.export import BatchSpanProcessor
    except ImportError:
        log.warning("OTEL_ENABLED but opentelemetry extra is not installed; tracing disabled")
        return False
    provider = TracerProvider(
        resource=Resource.create({"service.name": service_name}), id_generator=AwsXRayIdGenerator()
    )
    provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter()))  # OTEL_EXPORTER_OTLP_ENDPOINT
    trace.set_tracer_provider(provider)
    FastAPIInstrumentor.instrument_app(app, excluded_urls="healthz")
    log.info("tracing enabled")
    return True
