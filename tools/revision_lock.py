#!/usr/bin/env python3
"""Generate digest-qualified candidate revision lock for v1."""
from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any

if str(Path(__file__).resolve().parents[1]) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.gate_common import canonical_json, sha256_file, sha256_text

REPO = Path(__file__).resolve().parents[1]
REVISION_DIR = REPO / "spec/v1"
FIXTURES = REPO / "fixtures/v1"
LOCK_PATH = REVISION_DIR / "revision.lock.json"


def digest_paths(glob: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for path in sorted(REPO.glob(glob)):
        if path.is_file():
            out[str(path.relative_to(REPO))] = sha256_file(path)
    return out


def build_lock() -> dict[str, Any]:
    normative = digest_paths("spec/v1/*.md")
    normative.update(digest_paths("spec/v1/schema/**/*.md"))
    normative.update(digest_paths("spec/v1/schema/**/*.json"))
    fixtures = digest_paths("fixtures/v1/**/*.json")
    generated = {
        "rules.json": sha256_file(REVISION_DIR / "rules.json"),
        "semantic-manifest.json": sha256_file(REVISION_DIR / "semantic-manifest.json"),
    }
    lock = {
        "schema_version": "revision-lock/v1",
        "spec_revision": "v1",
        "status": "current",
        "generated_by": "tools/revision_lock.py",
        "normative_digests": normative,
        "fixture_digests": fixtures,
        "generated_artifact_digests": generated,
    }
    lock["lock_digest"] = sha256_text(
        canonical_json({k: v for k, v in lock.items() if k != "lock_digest"})
    )
    return lock


def main() -> int:
    mode = "--check" if "--check" in sys.argv else "--write"
    lock = build_lock()
    rendered = json.dumps(lock, indent=2, ensure_ascii=False) + "\n"
    if mode == "--write":
        LOCK_PATH.write_text(rendered, encoding="utf-8")
        print(f"revision_lock: wrote {LOCK_PATH}")
        return 0
    if not LOCK_PATH.is_file() or LOCK_PATH.read_text(encoding="utf-8") != rendered:
        print("revision_lock: stale lock", file=sys.stderr)
        return 1
    print("revision_lock: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
