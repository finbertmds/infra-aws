-- 会員 CustomerRI: UPSERT by card_number. PII minimised at ingestion:
--   e-mail / mobile e-mail / phone -> HMAC-SHA256 hex (join key, not reversible without the key)
--   birth date -> first day of month
-- Names and addresses are kept (business requirement assumption) — restrict SELECT on this
-- table to the roles that need them (see sql/grants/001_roles.sql).

CREATE TABLE IF NOT EXISTS `customer_ri` (
    `card_number`          CHAR(16)      NOT NULL COMMENT 'カード番号',
    `last_purchase_date`   DATE          NULL     COMMENT '最終購買日',
    `point_balance`        BIGINT        NULL     COMMENT 'ポイント残高',
    `last_name_kana`       VARCHAR(100)  NULL,
    `first_name_kana`      VARCHAR(100)  NULL,
    `last_name_kanji`      VARCHAR(100)  NULL,
    `first_name_kanji`     VARCHAR(100)  NULL,
    `birth_month`          DATE          NULL     COMMENT '生年月 (day fixed to 1)',
    `gender`               CHAR(1)       NULL     COMMENT 'M / F / U',
    `phone_hash`           CHAR(64)      NULL     COMMENT 'HMAC-SHA256(phone digits)',
    `postal_code`          CHAR(7)       NULL,
    `address_line1`        VARCHAR(255)  NULL,
    `address_line2`        VARCHAR(255)  NULL,
    `mobile_email_hash`    CHAR(64)      NULL     COMMENT 'HMAC-SHA256(lower(trim(mobile e-mail)))',
    `email_hash`           CHAR(64)      NULL     COMMENT 'HMAC-SHA256(lower(trim(e-mail)))',
    `batch_id`             CHAR(36)      NOT NULL,
    `run_id`               VARCHAR(255)  NOT NULL,
    `source_file_name`     VARCHAR(255)  NOT NULL,
    `source_s3_key`        VARCHAR(1024) NOT NULL,
    `source_version_id`    VARCHAR(1024) NOT NULL,
    `source_ts`            DATETIME(6)   NULL,
    `processing_date_time` DATETIME(6)   NOT NULL,
    `created_at`           DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    `updated_at`           DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`card_number`) CLUSTERED,
    KEY `idx_customer_email_hash` (`email_hash`),
    KEY `idx_customer_phone_hash` (`phone_hash`)
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = '会員 (CustomerRI)';
