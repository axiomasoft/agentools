#!/usr/bin/env python3
"""Required offline fallback/SDK/cost/probe contracts. Live checks remain explicit pending opt-in."""
import json
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def run():
    reports = []
    for name in ('segments', 'cost', 'sdk', 'probe-guards'):
        process = subprocess.run(['php', str(HERE / (name + '.php'))], cwd=ROOT, text=True, capture_output=True, timeout=30)
        sys.stderr.write(process.stderr)
        report = json.loads(process.stdout)
        if process.returncode or not report.get('cases') or report.get('failures') != 0 or report.get('skips') != 0:
            raise RuntimeError('Required provider contract file failed: ' + name)
        reports.append(report)
    sys.path.insert(0, str(ROOT / 'tools'))
    import platform_gate
    rows = [row for report in reports for row in report['cases']]
    hashes = platform_gate.hashes(ROOT, platform_gate.PROVIDER_FALLBACK_INPUTS)
    return {'mode': 'contract-scripted', 'tier': 'contract-scripted', 'cases': rows, 'count': len(rows), 'failures': 0, 'skips': 0,
            'input_hashes': hashes, 'live': json.loads((HERE / 'profiles.json').read_text())['live'],
            'limitations': ['SDK wire checks use scripted HTTP; fallback boundary is in-memory and host must journal disclosure exposure before replacement IO.',
                            'No live provider calls, prices, expert/domain scoring, production or public qualification. Coordinator owns the sole read-only review.']}


if __name__ == '__main__':
    try:
        print(json.dumps(run()))
    except Exception as error:
        print(json.dumps({'cases': [], 'error': str(error)}))
        sys.exit(1)
