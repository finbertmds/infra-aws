import io
import stat
import zipfile

import pytest

from etl_framework.config import ZipLimits
from etl_framework.exceptions import UnsafeArchiveError
from etl_framework.zip_safe import safe_extract

LIMITS = ZipLimits(max_entries=3, max_entry_bytes=10_000, max_total_bytes=20_000, max_ratio=50,
                   allowed_extensions=(".csv",))


def make_zip(entries, *, symlink=None):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in entries:
            z.writestr(name, data)
        if symlink:
            info = zipfile.ZipInfo(symlink)
            info.external_attr = (stat.S_IFLNK | 0o777) << 16
            z.writestr(info, "target.csv")
    buf.seek(0)
    return buf


def test_extracts_with_generated_names(tmp_path):
    out = safe_extract(make_zip([("dir/a.csv", "1,2\n"), ("b.csv", "3\n")]), str(tmp_path), LIMITS)
    assert [p.archive_name for p in out] == ["b.csv", "dir/a.csv"]
    assert all(p.path.startswith(str(tmp_path)) and "part-" in p.path for p in out)
    assert (tmp_path / "part-0002.csv").read_text() == "1,2\n"


@pytest.mark.parametrize("entries, message", [
    ([("../evil.csv", "x")], "path traversal"),
    ([("/etc/evil.csv", "x")], "unsafe path"),
    ([("a\\..\\evil.csv", "x")], "unsafe path|path traversal"),   # zipfile normalises \\ to /
    ([("C:/evil.csv", "x")], "unsafe path"),
    ([("a.exe", "x")], "not allowed"),
    ([("inner.zip", "x")], "nested archive"),
    ([(f"{i}.csv", "x") for i in range(4)], "too many entries"),
    ([("big.csv", "0" * 15_000)], "declared size|exceeds|ratio"),
    ([("bomb.csv", "0" * 9_000)], "ratio"),
])
def test_rejects_unsafe_archives(tmp_path, entries, message):
    with pytest.raises(UnsafeArchiveError, match=message):
        safe_extract(make_zip(entries), str(tmp_path), LIMITS)


def test_rejects_symlink(tmp_path):
    with pytest.raises(UnsafeArchiveError, match="symlink|not allowed"):
        safe_extract(make_zip([("a.csv", "1")], symlink="link.csv"), str(tmp_path), LIMITS)


def test_rejects_non_zip(tmp_path):
    with pytest.raises(UnsafeArchiveError, match="not a valid zip"):
        safe_extract(io.BytesIO(b"not a zip"), str(tmp_path), LIMITS)


def test_rejects_empty_archive(tmp_path):
    with pytest.raises(UnsafeArchiveError, match="no files"):
        safe_extract(make_zip([]), str(tmp_path), LIMITS)
