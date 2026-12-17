"""Configuration-driven ETL framework: S3 files -> validation/transform -> TiDB.

The core modules are pure Python (compatible with Glue Python Shell 3.9).
Spark-specific code lives in ``etl_framework.spark`` and is imported only by Spark jobs.
"""

__version__ = "0.1.0"
