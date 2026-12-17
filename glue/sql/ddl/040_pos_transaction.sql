-- POS ジャーナル: APPEND with partition replace on (dt_kaiage_ymd, cd_tenpo).
-- Assumption: one input file carries the complete journal of its store for the business
-- dates it contains, so re-sending a corrected file replaces those partitions idempotently.

CREATE TABLE IF NOT EXISTS `tr_journal_pos` (
    `id`                   BIGINT        NOT NULL AUTO_RANDOM,
    `dt_kaiage_ymd`        DATE          NOT NULL COMMENT '買上年月日',
    `cd_tenpo`             CHAR(3)       NOT NULL COMMENT '店舗コード',
    `cd_bumon`             CHAR(2)       NOT NULL COMMENT '部門コード',
    `no_reji`              SMALLINT      NOT NULL COMMENT 'レジ番号',
    `no_receipt`           CHAR(4)       NOT NULL COMMENT 'レシート番号',
    `tm_kaiage_hms`        CHAR(6)       NULL     COMMENT '買上時間 HHMMSS',
    `no_kaiin`             VARCHAR(16)   NULL     COMMENT '会員番号 (NULL = 非会員)',
    `sb_kaiin`             TINYINT       NULL     COMMENT '会員種別',
    `cd_syohin`            VARCHAR(7)    NULL     COMMENT '商品コード',
    `cd_category`          CHAR(3)       NULL     COMMENT 'カテゴリコード',
    `cd_jan`               VARCHAR(13)   NULL     COMMENT 'JANコード',
    `ct_kaiage`            INT           NOT NULL COMMENT '買上数量',
    `kg_tanka`             INT           NULL     COMMENT '単価',
    `kg_kaiage`            BIGINT        NOT NULL COMMENT '買上金額',
    `kg_nebiki`            BIGINT        NULL     COMMENT '値引金額',
    `kg_genka`             BIGINT        NULL     COMMENT '原価金額',
    `batch_id`             CHAR(36)      NOT NULL,
    `run_id`               VARCHAR(255)  NOT NULL,
    `source_file_name`     VARCHAR(255)  NOT NULL,
    `source_s3_key`        VARCHAR(1024) NOT NULL,
    `source_version_id`    VARCHAR(1024) NOT NULL,
    `source_ts`            DATETIME(6)   NULL,
    `processing_date_time` DATETIME(6)   NOT NULL,
    `created_at`           DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    PRIMARY KEY (`id`) CLUSTERED,
    KEY `idx_journal_partition` (`dt_kaiage_ymd`, `cd_tenpo`),
    KEY `idx_journal_member` (`no_kaiin`, `dt_kaiage_ymd`)
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = 'POS ジャーナル明細';

-- 日別 店舗 部門 売上 (rebuilt per (date, store) after each publish by the pos_transaction plugin).
CREATE TABLE IF NOT EXISTS `dm_sales_day` (
    `dt_kaiage_ymd`    DATE          NOT NULL,
    `cd_tenpo`         CHAR(3)       NOT NULL,
    `cd_bumon`         CHAR(2)       NOT NULL,
    `receipt_count`    BIGINT        NOT NULL COMMENT '客数 (distinct register+receipt)',
    `item_count`       BIGINT        NOT NULL COMMENT '明細件数',
    `sales_qty`        BIGINT        NOT NULL COMMENT '売上数量',
    `sales_amount`     BIGINT        NOT NULL COMMENT '売上金額',
    `discount_amount`  BIGINT        NULL     COMMENT '値引金額',
    `cost_amount`      BIGINT        NULL     COMMENT '原価金額',
    `batch_id`         CHAR(36)      NOT NULL COMMENT 'batch that last refreshed the row',
    `refreshed_at`     DATETIME(6)   NOT NULL,
    PRIMARY KEY (`dt_kaiage_ymd`, `cd_tenpo`, `cd_bumon`) CLUSTERED
) DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_bin COMMENT = '日別店舗部門売上';
