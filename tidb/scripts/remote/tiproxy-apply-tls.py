#!/usr/bin/env python3
"""Add the installed SQL TLS certificate paths to TiUP's generated TOML."""

import argparse
import json
import os
import re
import stat
import tempfile
from pathlib import Path


def with_tls_paths(config: str, cert: Path, key: Path) -> str:
    section = '[security.server-tls]'
    entries = f'cert = {json.dumps(str(cert))}\nkey = {json.dumps(str(key))}\n'
    header = re.search(r'^[ \t]*\[security\.server-tls\][ \t]*(?:#[^\n]*)?\n?', config, re.MULTILINE)
    if not header:
        return f'{config.rstrip()}\n\n{section}\n{entries}'

    remainder = config[header.end():]
    following = re.search(r'^[ \t]*\[', remainder, re.MULTILINE)
    end = following.start() if following else len(remainder)
    body = re.sub(r'^[ \t]*(?:cert|key)[ \t]*=[^\n]*(?:\n|$)', '', remainder[:end], flags=re.MULTILINE)
    return f'{config[:header.end()].rstrip()}\n{entries}{body}{remainder[end:]}'


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('config', type=Path)
    parser.add_argument('certificate', type=Path)
    parser.add_argument('private_key', type=Path)
    args = parser.parse_args()

    for path in (args.certificate, args.private_key):
        with path.open('rb') as stream:
            if not stream.read(1):
                parser.error(f'TLS file is empty: {path}')

    config = args.config.read_text()
    updated = with_tls_paths(config, args.certificate, args.private_key)
    if updated == config:
        return

    mode = stat.S_IMODE(args.config.stat().st_mode)
    with tempfile.NamedTemporaryFile(mode='w', dir=args.config.parent, delete=False) as stream:
        temporary = Path(stream.name)
    try:
        temporary.write_text(updated)
        temporary.chmod(mode)
        os.replace(temporary, args.config)
    finally:
        temporary.unlink(missing_ok=True)


if __name__ == '__main__':
    main()
