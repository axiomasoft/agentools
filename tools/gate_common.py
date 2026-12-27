"""Helpers shared by the gate scripts: hashing, canonical JSON, UTC time, git HEAD.

Every digest the gates record is produced here, so a receipt written by one
tool is byte-for-byte verifiable by another.
"""

from __future__ import annotations

import hashlib
import json
import subprocess
from datetime import UTC, datetime
from pathlib import Path
from typing import Any


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_text(text: str) -> str:
    return sha256_bytes(text.encode("utf-8"))


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def canonical_json(value: Any) -> str:
    """Compact, key-sorted JSON that keeps non-ASCII characters."""
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def canonical_json_lf(value: Any) -> str:
    """`canonical_json` terminated by a newline, for files written to disk."""
    return canonical_json(value) + "\n"


def canonical_json_ascii_lf(value: Any) -> str:
    """ASCII-only canonical JSON terminated by a newline."""
    return json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(",", ":")) + "\n"


def now_iso() -> str:
    """Current UTC time with second precision, e.g. 2026-12-02T12:00:00Z."""
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def git_head_sha(repo: Path, error: type[Exception] = RuntimeError) -> str:
    """HEAD commit of `repo`; failures raise `error` so each gate keeps its own type."""
    proc = subprocess.run(
        ["git", "rev-parse", "HEAD"],
        cwd=repo,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise error(proc.stderr.strip() or "git rev-parse failed")
    return proc.stdout.strip()


def load_json(path: Path) -> Any:
    """Parse UTF-8 JSON file."""
    return json.loads(path.read_text(encoding="utf-8"))


def write_canonical_json(path: Path, value: Any, *, ascii_only: bool = False) -> None:
    """Write canonical sorted JSON with trailing newline, creating parent directories."""
    path.parent.mkdir(parents=True, exist_ok=True)
    text = canonical_json_ascii_lf(value) if ascii_only else canonical_json_lf(value)
    path.write_text(text, encoding="utf-8")


def load_yaml(text: str) -> Any:
    """Parse YAML via PyYAML safe_load."""
    try:
        import yaml
    except ImportError as error:
        raise RuntimeError("PyYAML is required: python3 -m pip install pyyaml") from error
    return yaml.safe_load(text)
