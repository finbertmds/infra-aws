-- GENERATED from src/config/datasets/pos_transaction.json by scripts/render_sql.py.
-- Do not edit by hand. Rows are keyed by batch_id; the loader deletes them after publish.
CREATE TABLE IF NOT EXISTS `stg_tr_journal_pos` (
    `batch_id` CHAR(36) NOT NULL,
    `row_key` CHAR(64) NOT NULL,
    `row_no` BIGINT NOT NULL,
    `source_s3_key` VARCHAR(1024) NOT NULL,
    `source_version_id` VARCHAR(1024) NOT NULL,
    `source_ts` DATETIME(6) NULL,
    `no_kaiin` VARCHAR(16) NULL,
    `cd_tenpo` CHAR(3) NULL,
    `cd_bumon` CHAR(2) NULL,
    `cd_category` CHAR(3) NULL,
    `cd_jan` VARCHAR(13) NULL,
    `ct_kaiage` INT NULL,
    `kg_tanka` INT NULL,
    `kg_kaiage` BIGINT NULL,
    `dt_kaiage_ymd` DATE NULL,
    `tm_kaiage_hms` CHAR(6) NULL,
    `kg_nebiki` BIGINT NULL,
    `sb_kaiin` TINYINT NULL,
    `kg_genka` BIGINT NULL,
    `no_reji` SMALLINT NULL,
    `cd_syohin` VARCHAR(7) NULL,
    `no_receipt` CHAR(4) NULL,
    `staged_at` DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`batch_id`, `row_key`) CLUSTERED
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin;
