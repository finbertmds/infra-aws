-- 店舗カレンダー: UPSERT load mode, out-of-order safe through source_ts.

CREATE TABLE IF NOT EXISTS `ms_calendar_tenpo` (
    `dt_eigyo_ymd`         DATE          NOT NULL COMMENT '営業日',
    `cd_tenpo`             VARCHAR(6)    NOT NULL COMMENT '店舗コード (LPAD 5)',
    `cd_tenpo_eda`         VARCHAR(2)    NOT NULL COMMENT '店舗枝番',
    `kb_kyuten`            BIGINT        NULL     COMMENT '休店区分 0/1',
    `kb_tenki_pm`          BIGINT        NULL,
    `kb_tenki_am`          BIGINT        NULL,
    `cd_youbi`             BIGINT        NOT NULL COMMENT '曜日コード 1-7',
    `nm_tenki_pm`          VARCHAR(200)  NULL,
    `nm_tenki_am`          VARCHAR(200)  NULL,
    `nm_youbi`             VARCHAR(200)  NULL,
    `id_usr_create`        VARCHAR(30)   NULL,
    `dt_create_ymd`        DATE          NULL,
    `id_usr_lastup`        VARCHAR(30)   NULL,
    `dt_lastup_ymd`        DATE          NULL,
    `batch_id`             CHAR(36)      NOT NULL,
    `run_id`               VARCHAR(255)  NOT NULL,
    `source_file_name`     VARCHAR(255)  NOT NULL,
    `source_s3_key`        VARCHAR(1024) NOT NULL,
    `source_version_id`    VARCHAR(1024) NOT NULL,
    `source_ts`            DATETIME(6)   NULL     COMMENT 'file timestamp; guards out-of-order updates',
    `processing_date_time` DATETIME(6)   NOT NULL,
    `created_at`           DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    `updated_at`           DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`dt_eigyo_ymd`, `cd_tenpo`, `cd_tenpo_eda`) CLUSTERED,
    KEY `idx_calendar_tenpo` (`cd_tenpo`, `dt_eigyo_ymd`)
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = '店舗カレンダー';
