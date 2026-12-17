-- GENERATED from src/config/datasets/ms_line_col.json by scripts/render_sql.py (review only).
-- load_mode = SNAPSHOT. Placeholders (%s) are bound by the loader, in this order:
--   batch_id, run_id, processing_date_time, batch_id [, chunk/partition params]

-- staging insert (idempotent)
INSERT INTO `stg_ms_line_col` (`batch_id`, `row_key`, `row_no`, `source_s3_key`, `source_version_id`, `source_ts`, `cd_line`, `nm_line`, `kn_line`, `cd_bumon`, `id_create_usr`, `dt_create_ymd`, `id_lastup_usr`, `dt_lastup_ymd`) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s) ON DUPLICATE KEY UPDATE `row_no` = VALUES(`row_no`);

-- reconciliation
SELECT COUNT(*) FROM `stg_ms_line_col` WHERE `batch_id` = %s;

-- publish (one transaction, pointer moved first, guarded by source_ts)
UPDATE `etl_dataset_state` SET `current_batch_id` = %s, `last_source_ts` = %s WHERE `dataset` = %s AND (`last_source_ts` IS NULL OR `last_source_ts` <= %s);
INSERT INTO `ms_line_col_snapshot` (`cd_line`, `nm_line`, `kn_line`, `cd_bumon`, `id_create_usr`, `dt_create_ymd`, `id_lastup_usr`, `dt_lastup_ymd`, `batch_id`, `run_id`, `source_file_name`, `source_s3_key`, `source_version_id`, `source_ts`, `processing_date_time`) SELECT d.`cd_line`, d.`nm_line`, d.`kn_line`, d.`cd_bumon`, d.`id_create_usr`, d.`dt_create_ymd`, d.`id_lastup_usr`, d.`dt_lastup_ymd`, %s, %s, SUBSTRING_INDEX(d.`source_s3_key`, '/', -1), d.`source_s3_key`, d.`source_version_id`, d.`source_ts`, %s FROM (SELECT `cd_line`, `nm_line`, `kn_line`, `cd_bumon`, `id_create_usr`, `dt_create_ymd`, `id_lastup_usr`, `dt_lastup_ymd`, `source_s3_key`, `source_version_id`, `source_ts` FROM (SELECT s.*, ROW_NUMBER() OVER (PARTITION BY `cd_bumon`, `cd_line` ORDER BY s.`source_ts` DESC, s.`source_s3_key` DESC, s.`row_no` DESC) AS `_rn` FROM `stg_ms_line_col` s WHERE s.`batch_id` = %s) r WHERE r.`_rn` = 1) d;

-- cleanup
DELETE FROM `stg_ms_line_col` WHERE `batch_id` = %s LIMIT 10000;
