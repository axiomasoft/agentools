#!/usr/bin/env python3
"""Cross-SDK voice/1 golden-replay parity smoke runner (Rust vs PHP, P1.3).

Starts deterministic loopback instances of `fake_loqum_gateway.py`, executes
both Rust (`agentools-voice-loqum::golden_replay_smoke`) and PHP
(`VoiceGoldenReplaySmokeTest`) against identical scenarios S-V1..S-V6, and
asserts exact field-for-field parity between both clients. Zero Docker/LiveKit.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import threading
from pathlib import Path
from typing import Any

# Allow running directly as `python3 conformance/voice_v1/golden_voice_smoke.py`
THIS_DIR = Path(__file__).resolve().parent
if str(THIS_DIR) not in sys.path:
    sys.path.insert(0, str(THIS_DIR))

from fake_loqum_gateway import FakeLoqumGatewayServer  # noqa: E402


def _run_against_fresh_gateway(
    cmd: list[str], cwd: Path, report_path: Path
) -> dict[str, Any]:
    server = FakeLoqumGatewayServer(
        ("127.0.0.1", 0),
        drop_session_response_once={"visit_7"},
    )
    host, port = server.server_address[:2]
    origin = f"http://{host}:{port}"
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()

    env = os.environ.copy()
    env["VOICE_FAKE_GATEWAY_URL"] = origin
    env["VOICE_GOLDEN_REPORT_PATH"] = str(report_path)

    try:
        proc = subprocess.run(
            cmd,
            cwd=str(cwd),
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)

    if proc.returncode != 0:
        raise RuntimeError(
            f"Command failed ({proc.returncode}): {' '.join(cmd)}\n"
            f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )

    if not report_path.is_file():
        raise RuntimeError(f"Expected golden report at {report_path}, not produced")

    return json.loads(report_path.read_text(encoding="utf-8"))


def main() -> int:
    repo_root = THIS_DIR.parent.parent
    rust_dir = repo_root / "rust"
    bot_phpunit = repo_root / "packages" / "agentools-bot" / "vendor" / "bin" / "phpunit"
    phpunit_bin = bot_phpunit if bot_phpunit.is_file() else repo_root / "php" / "vendor" / "bin" / "phpunit"
    bot_config = repo_root / "packages" / "agentools-bot" / "phpunit.xml"
    php_test = (
        repo_root
        / "packages"
        / "agentools-bot"
        / "tests"
        / "Unit"
        / "VoiceGoldenReplaySmokeTest.php"
    )
    php_cmd = [str(phpunit_bin)]
    if bot_phpunit.is_file() and bot_config.is_file():
        php_cmd.extend(["-c", str(bot_config)])
    php_cmd.append(str(php_test))

    with tempfile.TemporaryDirectory(prefix="agt_voice_parity_") as tmp:
        tmp_path = Path(tmp)
        rust_report_path = tmp_path / "rust_report.json"
        php_report_path = tmp_path / "php_report.json"

        rust_report = _run_against_fresh_gateway(
            [
                "cargo",
                "test",
                "-p",
                "agentools-voice-loqum",
                "--test",
                "golden_replay_smoke",
                "--",
                "--nocapture",
            ],
            cwd=rust_dir,
            report_path=rust_report_path,
        )

        php_report = _run_against_fresh_gateway(
            php_cmd,
            cwd=repo_root,
            report_path=php_report_path,
        )

    if rust_report != php_report:
        print(
            json.dumps(
                {
                    "status": "MISMATCH",
                    "rust": rust_report,
                    "php": php_report,
                },
                ensure_ascii=False,
                indent=2,
            ),
            file=sys.stderr,
        )
        return 1

    print(
        json.dumps(
            {
                "status": "OK",
                "contract": "agentools.voice_golden_smoke.v1",
                "scenarios": ["S-V1", "S-V2", "S-V3", "S-V4", "S-V5", "S-V6"],
                "parity": "exact",
                "report": rust_report,
            },
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
