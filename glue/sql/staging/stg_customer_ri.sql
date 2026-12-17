-- GENERATED from src/config/datasets/customer_ri.json by scripts/render_sql.py.
-- Do not edit by hand. Rows are keyed by batch_id; the loader deletes them after publish.
CREATE TABLE IF NOT EXISTS `stg_customer_ri` (
    `batch_id` CHAR(36) NOT NULL,
    `row_key` CHAR(64) NOT NULL,
    `row_no` BIGINT NOT NULL,
    `source_s3_key` VARCHAR(1024) NOT NULL,
    `source_version_id` VARCHAR(1024) NOT NULL,
    `source_ts` DATETIME(6) NULL,
    `card_number` CHAR(16) NULL,
    `last_purchase_date` DATE NULL,
    `point_balance` BIGINT NULL,
    `last_name_kana` VARCHAR(100) NULL,
    `first_name_kana` VARCHAR(100) NULL,
    `last_name_kanji` VARCHAR(100) NULL,
    `first_name_kanji` VARCHAR(100) NULL,
    `birth_month` DATE NULL,
    `gender` CHAR(1) NULL,
    `phone_hash` CHAR(64) NULL,
    `postal_code` CHAR(7) NULL,
    `address_line1` VARCHAR(255) NULL,
    `address_line2` VARCHAR(255) NULL,
    `mobile_email_hash` CHAR(64) NULL,
    `email_hash` CHAR(64) NULL,
    `staged_at` DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`batch_id`, `row_key`) CLUSTERED
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin;
