-- Database permission model (run as the migration/admin account; replace <db> and passwords
-- are NEVER stored here — create users with a generated password and put it in Secrets Manager).
--
--   etl_migrator : DDL (this repository's sql/ddl, sql/staging, sql/management) — humans/CI only
--   etl_loader   : the Glue jobs. DML only on etl_* , stg_* and target tables. No DROP/ALTER.
--   app_reader   : consumers. SELECT on business tables/views, no access to stg_* / etl_*.
--
-- FULL_REFRESH datasets need CREATE + DROP for <table>__new/__old; none of the sample datasets
-- uses that mode, so the loader does not get DDL privileges.

CREATE ROLE IF NOT EXISTS 'etl_loader_role', 'app_reader_role';

GRANT SELECT, INSERT, UPDATE ON `<db>`.`etl_dataset_state` TO 'etl_loader_role';
GRANT SELECT, INSERT, UPDATE ON `<db>`.`etl_batch_history` TO 'etl_loader_role';
GRANT SELECT, INSERT, UPDATE ON `<db>`.`etl_file_history`  TO 'etl_loader_role';
GRANT SELECT, INSERT, DELETE ON `<db>`.`etl_error_detail`  TO 'etl_loader_role';

GRANT SELECT, INSERT, UPDATE, DELETE ON `<db>`.`stg_ms_line_col`       TO 'etl_loader_role';
GRANT SELECT, INSERT, UPDATE, DELETE ON `<db>`.`stg_ms_calendar_tenpo` TO 'etl_loader_role';
GRANT SELECT, INSERT, UPDATE, DELETE ON `<db>`.`stg_customer_ri`       TO 'etl_loader_role';
GRANT SELECT, INSERT, UPDATE, DELETE ON `<db>`.`stg_tr_journal_pos`    TO 'etl_loader_role';

GRANT SELECT, INSERT, DELETE         ON `<db>`.`ms_line_col_snapshot` TO 'etl_loader_role';
GRANT SELECT, INSERT, UPDATE         ON `<db>`.`ms_calendar_tenpo`    TO 'etl_loader_role';
GRANT SELECT, INSERT, UPDATE         ON `<db>`.`customer_ri`          TO 'etl_loader_role';
GRANT SELECT, INSERT, DELETE         ON `<db>`.`tr_journal_pos`       TO 'etl_loader_role';
GRANT SELECT, INSERT, DELETE         ON `<db>`.`dm_sales_day`         TO 'etl_loader_role';

GRANT SELECT ON `<db>`.`ms_line_col`       TO 'app_reader_role';
GRANT SELECT ON `<db>`.`ms_calendar_tenpo` TO 'app_reader_role';
GRANT SELECT ON `<db>`.`tr_journal_pos`    TO 'app_reader_role';
GRANT SELECT ON `<db>`.`dm_sales_day`      TO 'app_reader_role';
-- customer_ri contains names/addresses: grant to a dedicated role only when required.

-- CREATE USER 'etl_loader'@'%' IDENTIFIED BY '<generated>' REQUIRE SSL;
-- GRANT 'etl_loader_role' TO 'etl_loader'@'%';
-- SET DEFAULT ROLE ALL TO 'etl_loader'@'%';
