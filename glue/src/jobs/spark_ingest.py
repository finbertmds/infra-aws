"""Glue Spark entry point (generic, configuration driven).

Same job arguments as ``python_shell_ingest.py``. Spark is used for ZIP inputs, PII
hashing at scale and large multi-file transaction loads.
"""
import sys

from pyspark.sql import SparkSession

from etl_framework.runner import run_job
from etl_framework.spark.stager import spark_stager


def main() -> None:
    spark = SparkSession.builder.appName("etl-ingest").getOrCreate()
    try:
        run_job(sys.argv[1:], spark_stager)
    finally:
        spark.stop()


if __name__ == "__main__":
    main()
