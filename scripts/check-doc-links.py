#!/usr/bin/env python3
"""Fail when a Markdown file links to a repository path that does not exist.

Only relative links are checked; URLs and pure #anchors are ignored. Run from
anywhere: python3 scripts/check-doc-links.py
"""
from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LINK = re.compile(r"\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
SKIP_PREFIXES = ("http://", "https://", "mailto:", "#")


def tracked_markdown() -> list[Path]:
    out = subprocess.run(
        ["git", "ls-files", "*.md"], cwd=ROOT, check=True, capture_output=True, text=True
    ).stdout
    return [ROOT / line for line in out.splitlines() if line]


def broken_links(path: Path) -> list[str]:
    errors: list[str] = []
    in_fence = False
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if line.lstrip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for target in LINK.findall(line):
            if target.startswith(SKIP_PREFIXES) or "<" in target:
                continue
            relative = target.split("#", 1)[0]
            if relative and not (path.parent / relative).exists():
                errors.append(f"{path.relative_to(ROOT)}:{number}: missing {target}")
    return errors


def main() -> int:
    errors = [error for path in tracked_markdown() for error in broken_links(path)]
    for error in errors:
        print(error, file=sys.stderr)
    print(f"doc links: {'FAIL' if errors else 'ok'} ({len(errors)} broken)")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
