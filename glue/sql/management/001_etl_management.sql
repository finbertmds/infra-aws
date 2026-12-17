-- ETL management tables (TiDB v7.5+ / v8.x, MySQL compatible).
-- Run once per environment with the migration account (not the ETL account).
-- Timestamps are stored in JST (the ETL session sets time_zone = '+09:00').

-- One row per dataset: lease lock, snapshot pointer and out-of-order watermark.
CREATE TABLE IF NOT EXISTS `etl_dataset_state` (
    `dataset`           VARCHAR(64)  NOT NULL COMMENT 'dataset name (= config file name)',
    `current_batch_id`  CHAR(36)     NULL     COMMENT 'SNAPSHOT: batch exposed by the view',
    `last_source_ts`    DATETIME(6)  NULL     COMMENT 'newest published source timestamp',
    `lock_owner`        VARCHAR(255) NULL     COMMENT 'job_run_id holding the lease',
    `lock_expires_at`   DATETIME(6)  NULL     COMMENT 'lease expiry; an expired lease can be taken over',
    `created_at`        DATETIME(6)  NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    `updated_at`        DATETIME(6)  NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`dataset`) CLUSTERED
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = 'ETL dataset state and lease lock';

-- One row per job execution attempt (including SKIPPED duplicates).
CREATE TABLE IF NOT EXISTS `etl_batch_history` (
    `batch_id`          CHAR(36)      NOT NULL,
    `dataset`           VARCHAR(64)   NOT NULL,
    `run_id`            VARCHAR(255)  NOT NULL COMMENT 'Glue JobRunId',
    `job_name`          VARCHAR(255)  NOT NULL,
    `job_run_id`        VARCHAR(255)  NOT NULL,
    `execution_id`      VARCHAR(2048) NOT NULL COMMENT 'Step Functions execution ARN or manual',
    `trigger_type`      VARCHAR(16)   NOT NULL COMMENT 'event | schedule | manual',
    `status`            VARCHAR(16)   NOT NULL COMMENT 'RUNNING | SUCCESS | FAILED | SKIPPED',
    `source_ts`         DATETIME(6)   NULL     COMMENT 'business timestamp of the newest input file',
    `file_count`        INT           NOT NULL DEFAULT 0,
    `source_bucket`     VARCHAR(255)  NULL,
    `source_key`        VARCHAR(1024) NULL     COMMENT 'set when the batch has exactly one file',
    `source_version_id` VARCHAR(1024) NULL,
    `total_records`     BIGINT        NOT NULL DEFAULT 0,
    `success_records`   BIGINT        NOT NULL DEFAULT 0,
    `error_records`     BIGINT        NOT NULL DEFAULT 0,
    `loaded_records`    BIGINT        NOT NULL DEFAULT 0 COMMENT 'rows inserted/updated in the target',
    `published`         TINYINT(1)    NOT NULL DEFAULT 0,
    `force_rerun`       TINYINT(1)    NOT NULL DEFAULT 0,
    `error_code`        VARCHAR(64)   NULL,
    `error_message`     VARCHAR(2000) NULL     COMMENT 'never contains row values',
    `details`           JSON          NULL,
    `started_at`        DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    `ended_at`          DATETIME(6)   NULL,
    `updated_at`        DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`batch_id`) NONCLUSTERED,
    KEY `idx_batch_dataset_started` (`dataset`, `started_at`),
    KEY `idx_batch_dataset_status` (`dataset`, `status`, `started_at`)
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin SHARD_ROW_ID_BITS = 4
  COMMENT = 'ETL batch (job run) history';

-- One row per (dataset, S3 object version). The unique key is the duplicate-event guard.
CREATE TABLE IF NOT EXISTS `etl_file_history` (
    `file_id`        BIGINT        NOT NULL AUTO_RANDOM,
    `dataset`        VARCHAR(64)   NOT NULL,
    `bucket`         VARCHAR(63)   NOT NULL,
    `s3_key`         VARCHAR(1024) NOT NULL,
    `version_id`     VARCHAR(1024) NOT NULL,
    `etag`           VARCHAR(128)  NULL,
    `size_bytes`     BIGINT        NULL,
    `source_ts`      DATETIME(6)   NULL,
    `status`         VARCHAR(16)   NOT NULL COMMENT 'PENDING | RUNNING | SUCCESS | FAILED | SKIPPED',
    `batch_id`       CHAR(36)      NULL     COMMENT 'last batch that processed this version',
    `attempt_count`  INT           NOT NULL DEFAULT 1 COMMENT 'number of deliveries / runs seen',
    `first_seen_at`  DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    `last_seen_at`   DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    `processed_at`   DATETIME(6)   NULL,
    PRIMARY KEY (`file_id`) CLUSTERED,
    UNIQUE KEY `uk_file_version` (`dataset`, `bucket`, `s3_key`(512), `version_id`(255)),
    KEY `idx_file_dataset_status` (`dataset`, `status`, `source_ts`),
    KEY `idx_file_batch` (`batch_id`)
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = 'Imported S3 object versions';

-- Row level errors (codes and positions only — never the rejected values, which may be PII).
CREATE TABLE IF NOT EXISTS `etl_error_detail` (
    `error_id`       BIGINT        NOT NULL AUTO_RANDOM,
    `batch_id`       CHAR(36)      NOT NULL,
    `s3_key`         VARCHAR(1024) NULL,
    `row_no`         BIGINT        NOT NULL,
    `column_name`    VARCHAR(255)  NULL,
    `error_code`     VARCHAR(64)   NOT NULL,
    `error_message`  VARCHAR(500)  NOT NULL,
    `created_at`     DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`error_id`) CLUSTERED,
    KEY `idx_error_batch` (`batch_id`, `row_no`)
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = 'ETL row level errors (sampled, capped per batch)';
