-- GENERATED from src/config/datasets/ms_calendar_tenpo.json by scripts/render_sql.py.
-- Do not edit by hand. Rows are keyed by batch_id; the loader deletes them after publish.
CREATE TABLE IF NOT EXISTS `stg_ms_calendar_tenpo` (
    `batch_id` CHAR(36) NOT NULL,
    `row_key` CHAR(64) NOT NULL,
    `row_no` BIGINT NOT NULL,
    `source_s3_key` VARCHAR(1024) NOT NULL,
    `source_version_id` VARCHAR(1024) NOT NULL,
    `source_ts` DATETIME(6) NULL,
    `dt_eigyo_ymd` DATE NULL,
    `cd_tenpo` VARCHAR(6) NULL,
    `cd_tenpo_eda` VARCHAR(2) NULL,
    `kb_kyuten` BIGINT NULL,
    `kb_tenki_pm` BIGINT NULL,
    `kb_tenki_am` BIGINT NULL,
    `cd_youbi` BIGINT NULL,
    `nm_tenki_pm` VARCHAR(200) NULL,
    `nm_tenki_am` VARCHAR(200) NULL,
    `nm_youbi` VARCHAR(200) NULL,
    `id_usr_create` VARCHAR(30) NULL,
    `dt_create_ymd` DATE NULL,
    `id_usr_lastup` VARCHAR(30) NULL,
    `dt_lastup_ymd` DATE NULL,
    `staged_at` DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`batch_id`, `row_key`) CLUSTERED
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin;
