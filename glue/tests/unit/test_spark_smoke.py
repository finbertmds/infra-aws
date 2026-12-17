"""Runs only where pyspark is installed (Glue Docker image or Python 3.10-3.13 + Java 17/21)."""
import pytest

pyspark = pytest.importorskip("pyspark", reason="pyspark not installed")


@pytest.mark.spark
def test_spark_session_smoke():
    from pyspark.sql import SparkSession
    spark = SparkSession.builder.master("local[1]").getOrCreate()
    try:
        assert spark.sparkContext.parallelize([1, 2, 3]).sum() == 6
    finally:
        spark.stop()
