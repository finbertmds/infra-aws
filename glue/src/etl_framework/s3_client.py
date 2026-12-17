"""Thin S3 wrapper. Every read is pinned to an object *version* so a file overwritten while
the job runs cannot change the data being loaded."""
from __future__ import annotations

import json
import os
import tempfile
from dataclasses import dataclass
from datetime import datetime
from typing import Any, Iterable, Iterator, List, Optional, Tuple

from .exceptions import InputContractError


@dataclass(frozen=True)
class ObjectInfo:
    bucket: str
    key: str
    version_id: str
    etag: str
    size: int
    last_modified: datetime


def parse_s3_uri(uri: str) -> Tuple[str, str]:
    if not uri.startswith("s3://"):
        raise ValueError(f"not an s3 uri: {uri}")
    bucket, _, key = uri[5:].partition("/")
    return bucket, key


class S3Store:
    def __init__(self, client: Any = None, tmp_dir: Optional[str] = None):
        if client is None:
            import boto3  # provided by the Glue runtime
            client = boto3.client("s3")
        self.client = client
        self.tmp_dir = tmp_dir or tempfile.gettempdir()

    def head(self, bucket: str, key: str, version_id: Optional[str] = None) -> ObjectInfo:
        kwargs = {"Bucket": bucket, "Key": key}
        if version_id:
            kwargs["VersionId"] = version_id
        r = self.client.head_object(**kwargs)
        vid = r.get("VersionId")
        if not vid or vid == "null":
            raise InputContractError("bucket versioning must be enabled (object has no VersionId)")
        return ObjectInfo(bucket, key, vid, r.get("ETag", "").strip('"'), int(r["ContentLength"]),
                          r["LastModified"])

    def download(self, info: ObjectInfo, sub_dir: str) -> str:
        """Download one object version to local disk and return the path."""
        target_dir = os.path.join(self.tmp_dir, sub_dir)
        os.makedirs(target_dir, exist_ok=True)
        path = os.path.join(target_dir, f"src-{abs(hash((info.key, info.version_id)))}")
        self.client.download_file(info.bucket, info.key, path, ExtraArgs={"VersionId": info.version_id})
        return path

    def list_keys(self, bucket: str, prefix: str) -> Iterator[str]:
        paginator = self.client.get_paginator("list_objects_v2")
        for page in paginator.paginate(Bucket=bucket, Prefix=prefix):
            for obj in page.get("Contents", []):
                if not obj["Key"].endswith("/"):
                    yield obj["Key"]

    def put_text(self, bucket: str, key: str, body: str, content_type: str = "application/json") -> None:
        self.client.put_object(Bucket=bucket, Key=key, Body=body.encode("utf-8"), ContentType=content_type)

    def put_json(self, bucket: str, key: str, data: Any) -> None:
        self.put_text(bucket, key, json.dumps(data, ensure_ascii=False, indent=2, default=str))

    def put_jsonl(self, bucket: str, key: str, rows: Iterable[dict]) -> None:
        self.put_text(bucket, key, "\n".join(json.dumps(r, ensure_ascii=False, default=str) for r in rows),
                      "application/x-ndjson")

    def upload_file(self, path: str, bucket: str, key: str) -> None:
        self.client.upload_file(path, bucket, key)

    def copy_version(self, info: ObjectInfo, dest_bucket: str, dest_key: str) -> None:
        self.client.copy_object(
            Bucket=dest_bucket, Key=dest_key,
            CopySource={"Bucket": info.bucket, "Key": info.key, "VersionId": info.version_id},
            MetadataDirective="COPY")

    def read_text(self, bucket: str, key: str) -> str:
        return self.client.get_object(Bucket=bucket, Key=key)["Body"].read().decode("utf-8")

    def delete_prefix(self, bucket: str, prefix: str) -> int:
        keys: List[dict] = [{"Key": k} for k in self.list_keys(bucket, prefix)]
        for i in range(0, len(keys), 1000):
            self.client.delete_objects(Bucket=bucket, Delete={"Objects": keys[i:i + 1000], "Quiet": True})
        return len(keys)
