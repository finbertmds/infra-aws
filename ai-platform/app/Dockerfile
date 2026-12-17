# One image for every workload: api, worker, catalog, tracking, run-task,
# migrate, bootstrap-db (selected by the container command).
FROM python:3.12-slim AS build
COPY --from=ghcr.io/astral-sh/uv:0.11.28 /uv /bin/uv
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy UV_PYTHON_DOWNLOADS=never
WORKDIR /app
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --extra otel --no-install-project
COPY src ./src
RUN uv sync --frozen --no-dev --extra otel --no-editable

FROM python:3.12-slim
# RDS CA bundle for DB_SSLMODE=verify-full (DB_SSLROOTCERT points here).
ADD --chmod=644 https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem /etc/ssl/rds/global-bundle.pem
RUN useradd --system --uid 10001 --no-create-home app
COPY --from=build /app/.venv /app/.venv
ENV PATH=/app/.venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PORT=8000
USER 10001
EXPOSE 8000
ENTRYPOINT ["aiplatform"]
CMD ["api"]
