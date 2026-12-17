-- GENERATED from src/config/datasets/pos_transaction.json by scripts/render_sql.py (review only).
-- load_mode = APPEND. Placeholders (%s) are bound by the loader, in this order:
--   batch_id, run_id, processing_date_time, batch_id [, chunk/partition params]

-- staging insert (idempotent)
INSERT INTO `stg_tr_journal_pos` (`batch_id`, `row_key`, `row_no`, `source_s3_key`, `source_version_id`, `source_ts`, `no_kaiin`, `cd_tenpo`, `cd_bumon`, `cd_category`, `cd_jan`, `ct_kaiage`, `kg_tanka`, `kg_kaiage`, `dt_kaiage_ymd`, `tm_kaiage_hms`, `kg_nebiki`, `sb_kaiin`, `kg_genka`, `no_reji`, `cd_syohin`, `no_receipt`) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s) ON DUPLICATE KEY UPDATE `row_no` = VALUES(`row_no`);

-- reconciliation
SELECT COUNT(*), SUM(`kg_kaiage`), SUM(`ct_kaiage`) FROM `stg_tr_journal_pos` WHERE `batch_id` = %s;

-- publish, per partition in one transaction
SELECT `dt_kaiage_ymd`, `cd_tenpo`, MAX(`source_ts`) FROM `stg_tr_journal_pos` WHERE `batch_id` = %s GROUP BY `dt_kaiage_ymd`, `cd_tenpo` ORDER BY `dt_kaiage_ymd`, `cd_tenpo`;
SELECT MAX(`source_ts`) FROM `tr_journal_pos` WHERE `dt_kaiage_ymd` = %s AND `cd_tenpo` = %s FOR UPDATE;
DELETE FROM `tr_journal_pos` WHERE `dt_kaiage_ymd` = %s AND `cd_tenpo` = %s;
INSERT INTO `tr_journal_pos` (`no_kaiin`, `cd_tenpo`, `cd_bumon`, `cd_category`, `cd_jan`, `ct_kaiage`, `kg_tanka`, `kg_kaiage`, `dt_kaiage_ymd`, `tm_kaiage_hms`, `kg_nebiki`, `sb_kaiin`, `kg_genka`, `no_reji`, `cd_syohin`, `no_receipt`, `batch_id`, `run_id`, `source_file_name`, `source_s3_key`, `source_version_id`, `source_ts`, `processing_date_time`) SELECT d.`no_kaiin`, d.`cd_tenpo`, d.`cd_bumon`, d.`cd_category`, d.`cd_jan`, d.`ct_kaiage`, d.`kg_tanka`, d.`kg_kaiage`, d.`dt_kaiage_ymd`, d.`tm_kaiage_hms`, d.`kg_nebiki`, d.`sb_kaiin`, d.`kg_genka`, d.`no_reji`, d.`cd_syohin`, d.`no_receipt`, %s, %s, SUBSTRING_INDEX(d.`source_s3_key`, '/', -1), d.`source_s3_key`, d.`source_version_id`, d.`source_ts`, %s FROM (SELECT `no_kaiin`, `cd_tenpo`, `cd_bumon`, `cd_category`, `cd_jan`, `ct_kaiage`, `kg_tanka`, `kg_kaiage`, `dt_kaiage_ymd`, `tm_kaiage_hms`, `kg_nebiki`, `sb_kaiin`, `kg_genka`, `no_reji`, `cd_syohin`, `no_receipt`, `source_s3_key`, `source_version_id`, `source_ts` FROM (SELECT s.*, ROW_NUMBER() OVER (PARTITION BY `cd_bumon`, `cd_tenpo`, `no_reji`, `dt_kaiage_ymd`, `cd_syohin`, `no_kaiin`, `no_receipt`, `tm_kaiage_hms`, `cd_jan` ORDER BY s.`source_ts` DESC, s.`source_s3_key` DESC, s.`row_no` DESC) AS `_rn` FROM `stg_tr_journal_pos` s WHERE s.`batch_id` = %s AND s.`dt_kaiage_ymd` = %s AND s.`cd_tenpo` = %s) r WHERE r.`_rn` = 1) d;

-- cleanup
DELETE FROM `stg_tr_journal_pos` WHERE `batch_id` = %s LIMIT 10000;
