"""Runs only where pyspark is installed (Glue Docker image or Python 3.10-3.13 + Java 17/21)."""
import json

import pytest

from helpers import SAMPLES, TEST_HMAC_KEY, cfg

pyspark = pytest.importorskip("pyspark", reason="pyspark not installed")


@pytest.mark.spark
def test_spark_session_smoke():
    from pyspark.sql import SparkSession
    spark = SparkSession.builder.master("local[1]").getOrCreate()
    try:
        assert spark.sparkContext.parallelize([1, 2, 3]).sum() == 6
    finally:
        spark.stop()


@pytest.mark.spark
@pytest.mark.parametrize("split_bytes", ["128m", "1500b"])
def test_read_lines_keeps_cp932_bytes_and_order(split_bytes):
    from pyspark.sql import SparkSession

    from etl_framework.spark.partition import OK, process_partition
    from etl_framework.spark.stager import read_lines
    path = SAMPLES / "customer_ri/input/CustomerRI_20261217090000.csv"
    spark = SparkSession.builder.master("local[2]").getOrCreate()
    try:
        spark.conf.set("spark.sql.files.maxPartitionBytes", split_bytes)
        spark.conf.set("spark.sql.files.openCostInBytes", "0")
        lines = sorted(read_lines(spark, str(path)).collect(), key=lambda x: x[1])
    finally:
        spark.stop()
    assert [b for b, _ in lines] == path.read_bytes().splitlines()
    out = list(process_partition([(0, i + 1, b) for b, i in lines], json.dumps(cfg("customer_ri").raw),
                                 {0: ("k", "k", "v1", None)}, TEST_HMAC_KEY))
    assert sum(1 for r in out if r[0] == OK) == 101
