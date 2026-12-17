"""Parse every Python file with the Python 3.9 grammar (Glue Python Shell) — catches syntax
that only newer interpreters accept (match, except*, PEP 695 ...)."""
import ast
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
failed = 0
for path in sorted((ROOT / "src").rglob("*.py")):
    try:
        ast.parse(path.read_text(encoding="utf-8"), filename=str(path), feature_version=(3, 9))
    except SyntaxError as exc:
        failed += 1
        print(f"{path.relative_to(ROOT)}:{exc.lineno}: {exc.msg}")
print("syntax OK" if not failed else f"{failed} file(s) not Python 3.9 compatible")
sys.exit(1 if failed else 0)
