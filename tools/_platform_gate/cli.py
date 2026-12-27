"""CLI argument parser, execution dispatcher, and entrypoint for platform_gate."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

from tools._platform_gate.boundaries import check_boundaries, source_identity
from tools._platform_gate.models import CORE, ROOT, TESTING, GateError, digest, hashes, require, tool_version, utc
from tools._platform_gate.registry import REQUIRED, SUITES
from tools._platform_gate.validation import evaluation_receipt, run_suite


def parser():
    cli = argparse.ArgumentParser(description=__doc__)
    sub = cli.add_subparsers(dest="command", required=True)
    for name in ("check-spec", "check-boundaries", "test", "pg-test", "e2e", "qualify", "acceptance", "doctor"):
        command = sub.add_parser(name)
        command.add_argument("--receipt", type=Path, help="write truthful JSON evidence and stdout/stderr sidecars")
        if name in {"test", "pg-test"}:
            command.add_argument("--suite", required=True)
        if name == "pg-test":
            command.add_argument("--isolated", action="store_true", required=True)
        if name == "e2e":
            command.add_argument("--scenario", required=True)
        if name in {"qualify", "acceptance", "doctor"}:
            mode = command.add_mutually_exclusive_group(required=True)
            mode.add_argument("--offline", action="store_true")
            if name == "qualify":
                mode.add_argument("--live", action="store_true")
                command.add_argument("--provider")
                command.add_argument("--max-cost-minor", type=int)
                command.add_argument("--currency")
    return cli


def execute(args, root=ROOT, *, run_suite_fn=None):
    require(not getattr(args, "live", False), "live qualification is unregistered and requires separate execution scope; no provider called")
    require(not any(getattr(args, name, None) is not None for name in ("provider", "max_cost_minor", "currency")),
            "live provider/cost options are invalid in offline mode")
    if args.command == "check-boundaries":
        return [dict(check_boundaries(root), ok=True)]
    if args.command in {"test", "pg-test", "e2e"}:
        selected = ((getattr(args, "suite", None) or args.scenario, args.command),)
    else:
        selected = REQUIRED[args.command]
    results = []
    missing = [key for key in selected if key not in SUITES]
    require(not missing, "required suite not implemented/registered: " + ", ".join(
        f"{name} ({partition})" for name, partition in missing))
    runner = run_suite_fn or run_suite
    for key in selected:
        spec = SUITES.get(key)
        require(spec is not None, f"required suite not implemented/registered: {key[0]} ({key[1]})")
        require(key[1] != "pg-test" or spec.requires_pg, "PG partition must require real PostgreSQL")
        require(key[1] != "e2e" or (spec.requires_pg and spec.tier == "local-host-e2e"),
                "E2E requires real kernel + isolated PG partition")
        if args.command in {"qualify", "acceptance", "doctor"}:
            require(spec.mode != "tooling-self", "tooling self-check cannot qualify the platform")
        results.append(runner(root, spec, isolated=getattr(args, "isolated", False) or
                              args.command in {"qualify", "acceptance", "doctor", "e2e"}))
    return results


def main(argv=None, *, execute_fn=None):
    args = parser().parse_args(argv)
    started = utc()
    report = {"command": [sys.executable, "tools/platform_gate.py", *(argv if argv is not None else sys.argv[1:])],
              "started_at": started, "producer": "platform_gate", "results": [],
              "toolchain": {"python": sys.version, "platform": sys.platform},
              "cost": {"bound_minor": 0, "usage_minor": 0, "provider_calls": 0},
              "limitations": ["Private local evidence only; no live provider, host integration or production readiness claim."]}
    try:
        report["source"] = source_identity(ROOT)
        report["toolchain"].update(php=tool_version(["php", "--version"]),
                                   composer=tool_version(["composer", "--version"]))
        report["input_hashes"] = hashes(ROOT, [str(p.relative_to(ROOT)) for base in
            (ROOT / "spec/platform/v1", ROOT / "fixtures/platform/v1", ROOT / CORE, ROOT / TESTING)
            for p in sorted(base.rglob("*")) if p.is_file() and "vendor" not in p.parts
            and (p.suffix in {".json", ".lock", ".php", ".neon"})])
        report["input_hashes"].update(hashes(ROOT, (
            "spec/v1/revision.lock.json", "php/composer.json", "php/composer.lock",
            "spec/platform/v1/contract/architecture.json", "spec/platform/v1/contract/package-map.json",
            "spec/platform/v1/contract/bootstrap.json", "spec/platform/v1/contract/release-boundaries.json")))
        report["results"] = (execute_fn or execute)(args)
        report["ok"] = bool(report["results"]) and all(r["ok"] for r in report["results"])
    except (GateError, OSError, ValueError, subprocess.SubprocessError) as error:
        report.update(ok=False, error=str(error))
    report["finished_at"] = utc()
    if args.receipt:
        args.receipt.parent.mkdir(parents=True, exist_ok=True)
        for index, result in enumerate(report["results"]):
            for stream in ("stdout", "stderr"):
                if stream in result:
                    output = args.receipt.with_name(args.receipt.name + f".{index}.{stream}.log")
                    data = result.pop(stream).encode()
                    output.write_bytes(data)
                    result[stream] = {"path": str(output), "sha256": digest(data)}
    for result in report['results']:
        if result.get('ok') is True and (result.get('owner') in {'evaluation-harness','qualification-rollout'} or result.get('owner', '').startswith('evaluation-harness-')):
            result['evaluation_receipt'] = evaluation_receipt(result, report)
    if args.receipt:
        args.receipt.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0 if report["ok"] else 1
