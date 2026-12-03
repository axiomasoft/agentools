"""Check the provider CLI's offline and opt-in contracts."""
import json
import subprocess
from pathlib import Path

PROBE = Path(__file__).resolve().parents[2] / "conformance/platform/provider-fallback/probe.php"


def test_offline_probe() -> None:
    report = json.loads(subprocess.check_output(["php", PROBE, "--offline"], timeout=10))
    assert report["provider_calls"] == 0
    assert report["live"]["status"] == "pending_opt_in"
    assert report["qualification_claim"] is False


def test_live_probe_requires_host_bindings() -> None:
    result = subprocess.run(["php", PROBE, "--live"], capture_output=True, text=True, timeout=10)
    assert result.returncode == 1
    assert "PROVIDER_PROBE_REFUSED_OR_UNKNOWN" in result.stderr
