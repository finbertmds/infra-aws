import io

import pytest

from etl_framework.config import SourceConfig
from etl_framework.exceptions import InputContractError
from etl_framework.file_reader import iter_records


def src(**kw):
    base = dict(prefix="raw/x/", file_pattern=".*")
    base.update(kw)
    return SourceConfig(**base)


def read(data: bytes, **kw):
    return list(iter_records(io.BytesIO(data), src(**kw)))


def test_utf8_bom_is_stripped_and_tab_delimited():
    rows = read("﻿a\tb\n1\t日本\n".encode("utf-8"), delimiter="\t", quotechar="")
    assert rows == [(1, ["a", "b"]), (2, ["1", "日本"])]


def test_header_skipped_and_blank_lines_ignored():
    rows = read(b"h1,h2\r\n1,2\r\n\r\n3,4\r\n", header=True)
    assert rows == [(1, ["1", "2"]), (2, ["3", "4"])]


def test_cp932():
    rows = read("店舗,㈱テスト\n".encode("cp932"), encoding="cp932")
    assert rows == [(1, ["店舗", "㈱テスト"])]


def test_quoted_delimiter():
    assert read(b'"a,b",c\n') == [(1, ["a,b", "c"])]


def test_wrong_encoding_is_a_file_error():
    with pytest.raises(InputContractError, match="not valid utf-8"):
        read("店舗\n".encode("cp932"))


def test_malformed_quote_is_a_file_error():
    with pytest.raises(InputContractError, match="malformed CSV"):
        read(b'a,"b"x\n')


def test_fixed_width_bad_bytes_become_row_level():
    rows = read(b"abc\n\xff\xfe\n", format="fixed_width", encoding="ascii", record_length=3)
    assert rows[0] == (1, ["abc"])
    assert rows[1][0] == 2 and rows[1][1] != ["abc"]
