-- Operational queries and housekeeping (run manually or from a scheduled maintenance job).
-- Parameters are written as :name for readability; replace them when running by hand.

-- 1) Recent batches of a dataset
SELECT batch_id, status, trigger_type, source_key, total_records, success_records, error_records,
       loaded_records, error_code, LEFT(error_message, 200) AS error_message, started_at, ended_at
FROM etl_batch_history
WHERE dataset = :dataset
ORDER BY started_at DESC
LIMIT 50;

-- 2) Error breakdown of a batch
SELECT error_code, column_name, COUNT(*) AS cnt, MIN(row_no) AS first_row
FROM etl_error_detail
WHERE batch_id = :batch_id
GROUP BY error_code, column_name
ORDER BY cnt DESC;

-- 3) Files received but not loaded (missing events, failed runs)
SELECT dataset, s3_key, version_id, status, attempt_count, first_seen_at, processed_at
FROM etl_file_history
WHERE status IN ('PENDING', 'RUNNING', 'FAILED')
  AND first_seen_at < DATE_SUB(NOW(6), INTERVAL 2 HOUR)
ORDER BY first_seen_at;

-- 4) Stuck RUNNING batches (job killed before it could record the result)
SELECT batch_id, dataset, job_run_id, started_at
FROM etl_batch_history
WHERE status = 'RUNNING' AND started_at < DATE_SUB(NOW(6), INTERVAL 3 HOUR);
-- After confirming in the Glue console that the run is no longer active:
-- UPDATE etl_batch_history SET status = 'FAILED', error_code = 'ABANDONED', ended_at = NOW(6)
--  WHERE batch_id = :batch_id AND status = 'RUNNING';

-- 5) Release an orphaned lease (normally it simply expires)
-- UPDATE etl_dataset_state SET lock_owner = NULL, lock_expires_at = NULL WHERE dataset = :dataset;

-- 6) Roll back a SNAPSHOT dataset to a previous published batch (instant, no data copy)
-- UPDATE etl_dataset_state SET current_batch_id = :previous_batch_id WHERE dataset = :dataset;

-- 7) Retention: error details older than 180 days (repeat until 0 rows)
DELETE FROM etl_error_detail WHERE created_at < DATE_SUB(NOW(6), INTERVAL 180 DAY) LIMIT 10000;

-- 8) Orphan staging rows of FAILED batches older than 1 day (loader normally deletes them)
-- DELETE s FROM stg_customer_ri s JOIN etl_batch_history b ON b.batch_id = s.batch_id
--  WHERE b.status IN ('FAILED','SKIPPED') AND b.ended_at < DATE_SUB(NOW(6), INTERVAL 1 DAY);
