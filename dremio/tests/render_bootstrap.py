#!/usr/bin/env python3
"""Render terraform/templates/bootstrap.sh.tftpl like Terraform templatefile() does,
so the rendered user data can be checked with `bash -n` and ShellCheck offline.

Usage (from dremio/): python3 tests/render_bootstrap.py OUTPUT_DIR
Writes bootstrap-first-boot.sh and bootstrap-configure.sh. The authoritative
rendering is still Terraform's (tests in terraform/tests/dremio.tftest.hcl).
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = ROOT / "terraform" / "templates" / "bootstrap.sh.tftpl"
PLACEHOLDER = re.compile(r"(?<!\$)\$\{([a-z_]+)\}")


def render(mode: str) -> str:
    text = TEMPLATE.read_text(encoding="utf-8")
    if "%{" in text:
        raise SystemExit("template uses %{ directives; this renderer does not support them")
    values = {
        "mode": mode,
        "node_key": "dremio-1",
        "mount_point": "/dremio-data",
        "dremio_image": "dremio/dremio-oss:26.0.5@sha256:" + "b" * 64,
        "heap_mb": "",
        "direct_mb": "",
        "stop_timeout": "120",
        "guard_minutes": "240",
        "run_script": (ROOT / "scripts/remote/dremio-lab-run.sh").read_text(encoding="utf-8").strip(),
        "services_script": (ROOT / "scripts/remote/dremio-lab-services.sh").read_text(encoding="utf-8").strip(),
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
