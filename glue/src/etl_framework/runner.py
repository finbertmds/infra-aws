"""Bootstrap shared by the Glue entry scripts: arguments, config, secrets, TLS CA, clients."""
from __future__ import annotations

import json
import os
import tempfile
from typing import Any, Callable, List, Optional

from .config import DatasetConfig, load_config_file, load_config_text
from .custom import load_plugin
from .exceptions import ConfigError
from .glue_context import JobArgs
from .logger import get_logger
from .pipeline import IngestPipeline, RunContext, RunSummary, Stager
from .s3_client import S3Store, parse_s3_uri
from .tidb_client import TiDBClient, connect_pymysql
from .transformer import make_hmac_key

log = get_logger("etl.runner")


def load_dataset_config(args: JobArgs, s3: S3Store) -> DatasetConfig:
    name = f"{args.dataset}.json"
    if args.config_uri.startswith("s3://"):
        bucket, prefix = parse_s3_uri(args.config_uri.rstrip("/") + "/")
        cfg = load_config_text(s3.read_text(bucket, prefix + name))
    else:
        cfg = load_config_file(os.path.join(args.config_uri, name))
    if cfg.dataset != args.dataset:
        raise ConfigError(f"config file {name} declares dataset '{cfg.dataset}'")
    return cfg


def get_secret_json(secret_id: str, client: Any = None) -> dict:
    if client is None:
        import boto3
        client = boto3.client("secretsmanager")
    value = client.get_secret_value(SecretId=secret_id)["SecretString"]
    try:
        return json.loads(value)
    except json.JSONDecodeError as exc:
        raise ConfigError(f"secret {secret_id} is not JSON") from exc


def local_secret_from_env() -> dict:
    """Local development only: TIDB_HOST/TIDB_PORT/TIDB_USER/TIDB_PASSWORD/TIDB_DATABASE."""
    return {"host": os.environ.get("TIDB_HOST", "127.0.0.1"), "port": os.environ.get("TIDB_PORT", "4000"),
            "username": os.environ.get("TIDB_USER", "root"), "password": os.environ.get("TIDB_PASSWORD", ""),
            "dbname": os.environ.get("TIDB_DATABASE", "etl_local")}


def download_ca(args: JobArgs, s3: S3Store) -> Optional[str]:
    if not args.tidb_ca_uri:
        return None
    bucket, key = parse_s3_uri(args.tidb_ca_uri)
    path = os.path.join(tempfile.gettempdir(), "tidb-ca.pem")
    s3.client.download_file(bucket, key, path)
    return path


def run_job(argv: List[str], stager: Stager, *, s3: Optional[S3Store] = None,
            secret_loader: Callable[[str], dict] = get_secret_json) -> RunSummary:
    args = JobArgs.from_argv(argv)
    s3 = s3 or S3Store()
    cfg = load_dataset_config(args, s3)
    plugin = load_plugin(cfg.custom)
    secret = secret_loader(args.secret_id) if args.secret_id else local_secret_from_env()
    hmac_key = None
    if args.hmac_secret_id:
        hmac_key = make_hmac_key(secret_loader(args.hmac_secret_id).get("hmac_key"))
    ca_path = download_ca(args, s3)
    db = TiDBClient(lambda: connect_pymysql(secret, ca_path=ca_path, tls=args.tls))
    log.info("job starting", ctx={"dataset": cfg.dataset, "trigger": args.trigger,
                                  "load_mode": cfg.target.load_mode, "runtime": cfg.runtime.type,
                                  "s3_key": args.s3_key, "force_rerun": args.force_rerun})
    try:
        ctx = RunContext(cfg=cfg, args=args, s3=s3, db=db, hmac_key=hmac_key, plugin=plugin)
        summary = IngestPipeline(ctx, stager).run()
        log.info("job summary", ctx=summary.__dict__)
        return summary
    finally:
        db.close()
