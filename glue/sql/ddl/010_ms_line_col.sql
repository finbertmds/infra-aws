-- ライン マスタ: SNAPSHOT load mode.
-- ms_line_col_snapshot keeps the last N published snapshots (snapshot_retention).
-- ms_line_col (view) always shows the snapshot referenced by etl_dataset_state.current_batch_id,
-- so readers never see a half-loaded master and a rollback is a pointer update.

CREATE TABLE IF NOT EXISTS `ms_line_col_snapshot` (
    `batch_id`             CHAR(36)      NOT NULL,
    `cd_bumon`             CHAR(6)       NOT NULL COMMENT '部門コード (LPAD 6)',
    `cd_line`              CHAR(6)       NOT NULL COMMENT 'ラインコード (LPAD 6)',
    `nm_line`              VARCHAR(100)  NOT NULL COMMENT 'ライン名',
    `kn_line`              VARCHAR(100)  NULL     COMMENT 'ライン名カナ',
    `id_create_usr`        VARCHAR(6)    NULL,
    `dt_create_ymd`        DATETIME      NULL,
    `id_lastup_usr`        VARCHAR(6)    NULL,
    `dt_lastup_ymd`        DATETIME      NULL,
    `run_id`               VARCHAR(255)  NOT NULL,
    `source_file_name`     VARCHAR(255)  NOT NULL,
    `source_s3_key`        VARCHAR(1024) NOT NULL,
    `source_version_id`    VARCHAR(1024) NOT NULL,
    `source_ts`            DATETIME(6)   NULL,
    `processing_date_time` DATETIME(6)   NOT NULL,
    `created_at`           DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    `updated_at`           DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`batch_id`, `cd_bumon`, `cd_line`) CLUSTERED
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = 'ライン マスタ snapshots';

CREATE OR REPLACE VIEW `ms_line_col` AS
SELECT s.`cd_bumon`, s.`cd_line`, s.`nm_line`, s.`kn_line`,
       s.`id_create_usr`, s.`dt_create_ymd`, s.`id_lastup_usr`, s.`dt_lastup_ymd`,
       s.`batch_id`, s.`source_file_name`, s.`processing_date_time`
FROM `ms_line_col_snapshot` s
JOIN `etl_dataset_state` st
  ON st.`dataset` = 'ms_line_col' AND s.`batch_id` = st.`current_batch_id`;
