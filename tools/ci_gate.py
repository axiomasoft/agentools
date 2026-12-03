#!/usr/bin/env python3
"""Run one or all four conformance gate layers, in order.

CI and local checks use this entry point to execute the same checks and
stop on the first failing layer."""

from __future__ import annotations

import argparse
import json
import shlex
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REVISION = "spec/v1"
FIXTURES = "fixtures/v1"
REFERENCE_ADAPTER = "php conformance/adapters/reference/adapter.php"


def command(*parts: str) -> list[str]:
    return list(parts)


def run_checks(layer: int, title: str, checks: list[tuple[str, list[str]]]) -> int:
    """Печатает состав слоя и останавливает гейт на первом наблюдаемом отказе."""
    completed = 0
    for label, args in checks:
        print(f"  → {label}: {' '.join(args)}", flush=True)
        try:
            result = subprocess.run(args, cwd=ROOT, check=False)
        except OSError as error:
            print(f"  ! {label}: {error}", file=sys.stderr)
            result = subprocess.CompletedProcess(args, 1)
        completed += 1
        if result.returncode != 0:
            print(
                f'layer {layer}: {title} · checks: {completed} · FAIL: {label}',
                file=sys.stderr,
            )
            # Интерфейс gate намеренно двоичный: детали (включая 2 — ошибка
            # раннера) уже напечатаны дочерней командой, а CI нужен один
            # предсказуемый красный код для любого слоя.
            return 1
    print(f'layer {layer}: {title} · checks: {completed}')
    return 0


def registered_sdks() -> list[dict[str, str]]:
    """Читает будущий реестр P6.8, не подменяя его вторым носителем ревизии.

    Пока реестр не создан, SDK отсутствуют по факту. Это не делает слои 3/4
    пустыми: у них есть обязательные проверки раннера и эталона соответственно.
    """
    path = ROOT / "conformance/sdks.json"
    if not path.exists():
        print('→ The SDK registry has not yet been created (P6.8); number of registered SDKs: 0')
        return []
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
        entries = document["sdks"]
    except (OSError, json.JSONDecodeError, KeyError, TypeError) as error:
        raise ValueError(f'Unreadable SDK registry: {path}: {error}') from error
    if not isinstance(entries, list):
        raise ValueError('conformance/sdks.json: The `sdks` field should be an array.')
    result: list[dict[str, str]] = []
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError('conformance/sdks.json: The SDK entry should be an object.')
        required = ("id", "adapter_command", "test_command")
        if any(not isinstance(entry.get(key), str) or not entry[key] for key in required):
            raise ValueError('conformance/sdks.json: The SDK requires non-empty `id`, `adapter_command`, and `test_command` values.')
        result.append({key: entry[key] for key in required})
    print(f'→ Registered SDKs: {len(result)}')
    return result


def layer_one() -> int:
    return run_checks(1, 'lint and revision structure', [
        ('specification lint', command("python3", "tools/spec_lint.py", REVISION)),
        ('fixture structure', command("python3", "tools/spec_lint.py", "--fixtures-check", FIXTURES)),
    ])


def layer_two() -> int:
    # Ветка C DR-02 §6: ручных DTO пока нет, поэтому свежесть SDK-части не
    # подменяется вымышленной проверкой. Этот факт печатается до результата слоя.
    print("Layer 2 SDK generation check is inapplicable: the SDKs use handwritten types (DR-02 §6).")
    return run_checks(2, 'Freshness of derived artifacts from the revision', [
        ('rule index', command("python3", "tools/rules_index.py", "--check", REVISION)),
        ('closed authoring schemas', command("python3", "tools/close_schema.py", REVISION, "--check")),
        ('coverage report', command("python3", "tools/spec_lint.py", REVISION, "--coverage", "--check")),
    ])


def layer_three() -> int:
    # Тесты раннера — непустой предмет слоя, пока P7/P8 ещё не зарегистрировали SDK.
    checks = [
        ("PHPUnit conformance", command("conformance/vendor/bin/phpunit", "--configuration", "conformance/phpunit.xml")),
    ]
    try:
        sdks = registered_sdks()
    except ValueError as error:
        print(f'Layer 3: Incorrect SDK registry · Checks: 0 · FAIL: {error}', file=sys.stderr)
        return 1
    checks.extend((f"SDK tests {sdk['id']}", shlex.split(sdk["test_command"])) for sdk in sdks)
    return run_checks(3, 'modular and integration tests for the Runner and SDK', checks)


def layer_four() -> int:
    # Lockstep идёт первым: без общего якоря ревизии последующие прогоны SDK
    # не доказывают, что исполняют тот же замороженный корпус.
    checks = [
        ('lockstep revisions and manifests for the SDK', command(
            "php", "conformance/bin/lockstep", "--revision-dir", REVISION,
        )),
        ('self-test harness protocol', command(
            "php", "conformance/bin/harness-selftest", "--cases", f"{FIXTURES}/harness",
        )),
        ("integrated conformance gate", command("php", "conformance/bin/integrated-gate")),
    ]
    return run_checks(4, 'reference conformance, golden, harness, and SDK', checks)


LAYERS = {1: layer_one, 2: layer_two, 3: layer_three, 4: layer_four}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--layer", type=int, choices=sorted(LAYERS), help='run one layer')
    group.add_argument("--all", action="store_true", help='Run layers 1-4 and stop at the first failure.')
    args = parser.parse_args()

    sequence = sorted(LAYERS) if args.all else [args.layer]
    for layer in sequence:
        exit_code = LAYERS[layer]()
        if exit_code != 0:
            return exit_code
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
