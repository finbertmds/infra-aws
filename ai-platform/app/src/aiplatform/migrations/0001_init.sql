-- 0001: application schema (threads, jobs, outbox, demo business data).
CREATE SCHEMA IF NOT EXISTS app;

CREATE TABLE app.threads (
    id          uuid PRIMARY KEY,
    owner       text NOT NULL,
    title       text,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX threads_owner_idx ON app.threads (owner, created_at DESC);

CREATE TABLE app.jobs (
    id               uuid PRIMARY KEY,
    owner            text NOT NULL,
    type             text NOT NULL,
    params           jsonb NOT NULL DEFAULT '{}'::jsonb,
    status           text NOT NULL DEFAULT 'queued'
                     CHECK (status IN ('queued', 'running', 'succeeded', 'failed')),
    result           jsonb,
    error            text,
    attempts         integer NOT NULL DEFAULT 0,
    idempotency_key  text,
    thread_id        uuid REFERENCES app.threads (id) ON DELETE SET NULL,
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    started_at       timestamptz,
    finished_at      timestamptz
);
CREATE UNIQUE INDEX jobs_owner_idem_uq ON app.jobs (owner, idempotency_key) WHERE idempotency_key IS NOT NULL;
CREATE INDEX jobs_owner_idx ON app.jobs (owner, created_at DESC);
CREATE INDEX jobs_status_idx ON app.jobs (status, updated_at);

-- Transactional outbox: written in the same transaction as the job row,
-- published to SQS by the API (best effort) and by the relay-outbox task.
CREATE TABLE app.outbox (
    id            bigserial PRIMARY KEY,
    job_id        uuid NOT NULL REFERENCES app.jobs (id) ON DELETE CASCADE,
    queue         text NOT NULL,
    body          jsonb NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now(),
    published_at  timestamptz,
    attempts      integer NOT NULL DEFAULT 0,
    last_error    text
);
CREATE INDEX outbox_pending_idx ON app.outbox (created_at) WHERE published_at IS NULL;

CREATE TABLE app.catalog_items (
    sku          text PRIMARY KEY,
    title        text NOT NULL,
    price_cents  integer NOT NULL CHECK (price_cents >= 0),
    inventory    integer NOT NULL DEFAULT 0,
    source       text NOT NULL,
    updated_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE app.tracking_events (
    shipment_id  text NOT NULL,
    status       text NOT NULL,
    occurred_at  timestamptz NOT NULL,
    location     text,
    source       text NOT NULL,
    PRIMARY KEY (shipment_id, status, occurred_at)
);
