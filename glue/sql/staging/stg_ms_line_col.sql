-- GENERATED from src/config/datasets/ms_line_col.json by scripts/render_sql.py.
-- Do not edit by hand. Rows are keyed by batch_id; the loader deletes them after publish.
CREATE TABLE IF NOT EXISTS `stg_ms_line_col` (
    `batch_id` CHAR(36) NOT NULL,
    `row_key` CHAR(64) NOT NULL,
    `row_no` BIGINT NOT NULL,
    `source_s3_key` VARCHAR(1024) NOT NULL,
    `source_version_id` VARCHAR(1024) NOT NULL,
    `source_ts` DATETIME(6) NULL,
    `cd_line` CHAR(6) NULL,
    `nm_line` VARCHAR(100) NULL,
    `kn_line` VARCHAR(100) NULL,
    `cd_bumon` CHAR(6) NULL,
    `id_create_usr` VARCHAR(6) NULL,
    `dt_create_ymd` DATETIME NULL,
    `id_lastup_usr` VARCHAR(6) NULL,
    `dt_lastup_ymd` DATETIME NULL,
    `staged_at` DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`batch_id`, `row_key`) CLUSTERED
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin;
