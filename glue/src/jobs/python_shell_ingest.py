"""Glue Python Shell entry point (generic, configuration driven).

Job arguments (set by Terraform / Step Functions):
  --DATASET          dataset name (= src/config/datasets/<DATASET>.json)
  --CONFIG_URI       s3://<etl-bucket>/config/datasets/
  --DATA_BUCKET      data bucket name
  --SECRET_ID        Secrets Manager id of the TiDB credentials
  --TIDB_CA_URI      optional s3:// URI of the TiDB CA bundle (PEM)
  --S3_KEY / --S3_VERSION_ID   event-driven: the object version to load
  --TRIGGER          event | schedule | manual
  --FORCE_RERUN      true to reload a file version that was already loaded
  --SFN_EXECUTION_ID Step Functions execution ARN (for traceability)
"""
import sys

from etl_framework.python_stager import python_stager
from etl_framework.runner import run_job


def main() -> None:
    run_job(sys.argv[1:], python_stager)


if __name__ == "__main__":
    main()
