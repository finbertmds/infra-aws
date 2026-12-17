-- 0002: audit of scheduled task runs (run-task command).
CREATE TABLE app.task_runs (
    id           bigserial PRIMARY KEY,
    task         text NOT NULL,
    started_at   timestamptz NOT NULL DEFAULT now(),
    finished_at  timestamptz,
    ok           boolean,
    summary      jsonb
);
CREATE INDEX task_runs_task_idx ON app.task_runs (task, started_at DESC);
