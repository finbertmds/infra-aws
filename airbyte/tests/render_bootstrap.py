#!/usr/bin/env python3
"""Render terraform/templates/bootstrap.sh.tftpl like Terraform templatefile() does,
so the rendered user data can be checked with `bash -n` and ShellCheck offline.

Usage (from airbyte/): python3 tests/render_bootstrap.py OUTPUT_DIR
Writes bootstrap-first-boot.sh and bootstrap-configure.sh. The authoritative
rendering is still Terraform's (tests in terraform/tests/airbyte.tftest.hcl).
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = ROOT / "terraform" / "templates" / "bootstrap.sh.tftpl"
PLACEHOLDER = re.compile(r"(?<!\$)\$\{([a-z][a-z0-9_]*)\}")


def render(mode: str) -> str:
    text = TEMPLATE.read_text(encoding="utf-8")
    if "%{" in text:
        raise SystemExit("template uses %{ directives; this renderer does not support them")
    values = {
        "mode": mode,
        "node_key": "airbyte-1",
        "mount_point": "/airbyte-data",
        "region": "ap-northeast-1",
        "abctl_version": "v0.30.4",
        "abctl_sha256": "b" * 64,
        "chart_version": "2.1.1",
        "airbyte_port": "8000",
        "ingress_host": "",
        "low_resource_mode": "false",
        "sync_drain_seconds": "120",
        "stop_timeout": "180",
        "credentials_prefix": "/airbyte-lab/airbyte-lab/credentials",
        "admin_email": "admin@example.com",
        "guard_minutes": "240",
        "values_yaml": "global:\n  edition: community\nworker:\n  maxSyncWorkers: \"2\"\n",
        "services_script": (ROOT / "scripts/remote/airbyte-lab-services.sh").read_text(encoding="utf-8").strip(),
    }
    unknown = set(PLACEHOLDER.findall(text)) - set(values)
    if unknown:
        raise SystemExit(f"template uses unknown variables: {sorted(unknown)}")
    return PLACEHOLDER.sub(lambda m: values[m.group(1)], text).replace("$${", "${")


def main(argv) -> int:
    out = Path(argv[1]) if len(argv) > 1 else Path(".")
    out.mkdir(parents=True, exist_ok=True)
    for mode in ("first-boot", "configure"):
        path = out / f"bootstrap-{mode}.sh"
        path.write_bytes(render(mode).encode("utf-8"))
        print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
