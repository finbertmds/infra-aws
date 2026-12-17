"""Safe ZIP extraction.

Checks performed before *and while* extracting each entry:

- number of entries, per-entry and total uncompressed size (declared sizes are not trusted:
  bytes are counted while streaming),
- compression ratio (zip bomb),
- absolute paths, ``..`` segments, drive letters, backslashes, symlinks,
- encrypted entries, nested archives, extension allow-list.

Extracted files are written with generated names (``part-0001.csv``), never the names from
the archive, so path traversal is impossible even if a check were missed.
"""
from __future__ import annotations

import os
import stat
import zipfile
from dataclasses import dataclass
from pathlib import PurePosixPath
from typing import BinaryIO, List, Union

from .config import ZipLimits
from .exceptions import UnsafeArchiveError

_CHUNK = 1024 * 1024
_NESTED = (".zip", ".gz", ".7z", ".rar", ".tar", ".tgz", ".bz2", ".xz")


@dataclass(frozen=True)
class ExtractedFile:
    archive_name: str
    path: str
    size: int


def _check_name(info: zipfile.ZipInfo, limits: ZipLimits) -> str:
    name = info.filename
    if "\\" in name or name.startswith("/") or (len(name) > 1 and name[1] == ":"):
        raise UnsafeArchiveError(f"unsafe path in archive: {name!r}")
    parts = PurePosixPath(name).parts
    if any(p == ".." for p in parts):
        raise UnsafeArchiveError(f"path traversal in archive: {name!r}")
    mode = info.external_attr >> 16
    if stat.S_ISLNK(mode):
        raise UnsafeArchiveError(f"symlink in archive: {name!r}")
    if info.flag_bits & 0x1:
        raise UnsafeArchiveError(f"encrypted entry: {name!r}")
    ext = os.path.splitext(name)[1].lower()
    if ext in _NESTED:
        raise UnsafeArchiveError(f"nested archive not allowed: {name!r}")
    if ext not in limits.allowed_extensions:
        raise UnsafeArchiveError(f"extension {ext!r} not allowed: {name!r}")
    return name


def safe_extract(archive: Union[str, BinaryIO], dest_dir: str, limits: ZipLimits) -> List[ExtractedFile]:
    os.makedirs(dest_dir, exist_ok=True)
    try:
        zf = zipfile.ZipFile(archive)
    except zipfile.BadZipFile as exc:
        raise UnsafeArchiveError(f"not a valid zip file: {exc}") from None

    with zf:
        members = [i for i in zf.infolist() if not i.is_dir()]
        if not members:
            raise UnsafeArchiveError("archive contains no files")
        if len(members) > limits.max_entries:
            raise UnsafeArchiveError(f"too many entries: {len(members)} > {limits.max_entries}")
        declared_total = sum(i.file_size for i in members)
        if declared_total > limits.max_total_bytes:
            raise UnsafeArchiveError(f"declared size {declared_total} > {limits.max_total_bytes}")
        for info in members:
            _check_name(info, limits)
            if info.compress_size and info.file_size / info.compress_size > limits.max_ratio:
                raise UnsafeArchiveError(f"compression ratio too high for {info.filename!r}")

        extracted: List[ExtractedFile] = []
        total = 0
        for n, info in enumerate(sorted(members, key=lambda i: i.filename), 1):
            ext = os.path.splitext(info.filename)[1].lower()
            out_path = os.path.join(dest_dir, f"part-{n:04d}{ext}")
            written = 0
            with zf.open(info) as src, open(out_path, "wb") as dst:
                while True:
                    chunk = src.read(_CHUNK)
                    if not chunk:
                        break
                    written += len(chunk)
                    total += len(chunk)
                    if written > limits.max_entry_bytes:
                        raise UnsafeArchiveError(f"entry {info.filename!r} exceeds max_entry_bytes")
                    if total > limits.max_total_bytes:
                        raise UnsafeArchiveError("archive exceeds max_total_bytes")
                    if info.compress_size and written / info.compress_size > limits.max_ratio:
                        raise UnsafeArchiveError(f"compression ratio too high for {info.filename!r}")
                    dst.write(chunk)
            extracted.append(ExtractedFile(info.filename, out_path, written))
        return extracted
