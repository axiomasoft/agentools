"""Shared JSON/profile/schema-metric/reporting helpers for spec_lint."""

from __future__ import annotations

import json
import sys

from tools._spec_lint.constants import (
    REVISION_PROFILES,
    SCHEMA_MANY_KEYWORDS,
    SCHEMA_MAP_KEYWORDS,
    SCHEMA_ONE_KEYWORDS,
)


def resolve_profile(revision_dir):
    """Профиль выбирается по ИМЕНИ каталога ревизии. Неизвестное имя — отказ, а не
    молчаливый дефолт: линтер, применивший чужие конвенции, зелен по ошибке."""
    name = revision_dir.resolve().name
    profile = REVISION_PROFILES.get(name)
    if profile is None:
        known = ", ".join(sorted(REVISION_PROFILES))
        raise KeyError(f'Unknown revision {name!r}: no profile found (known profiles: {known})')
    return profile


def iter_schema_nodes(node, path="<root>"):
    """Обходит ВСЕ подсхемы документа, отдавая пару (путь, узел). Путь нужен в
    сообщениях: «где-то в схеме» не чинится, а `properties/kind/oneOf/3` чинится."""
    if isinstance(node, dict):
        yield path, node
        for key, value in node.items():
            yield from iter_schema_nodes(value, f"{path}/{key}")
    elif isinstance(node, list):
        for index, value in enumerate(node):
            yield from iter_schema_nodes(value, f"{path}/{index}")


def load_json(path, errors):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f'{path}: Invalid JSON ({exc})')
        return None


def revision_schema_files(revision_dir, profile):
    """Пары (файл, список A|B). Файлы `schema/authoring/**` не попадают в выборку
    `schema/*.json` — glob не рекурсивен, и это намеренно."""
    for rel, list_name in profile["schema_dirs"]:
        directory = revision_dir / rel
        if not directory.is_dir():
            continue
        for schema_file in sorted(directory.glob("*.json")):
            yield schema_file, list_name


def schema_metrics(schema, depth=0):
    """Единый физический walker D139: root=0, `$ref` не разыменовывается."""
    if isinstance(schema, bool):
        return depth, 1
    if not isinstance(schema, dict):
        raise TypeError(f'The schema node must be of type `object|boolean`, and the value is `{type(schema).__name__}`.')
    children = []
    for key in SCHEMA_MAP_KEYWORDS:
        value = schema.get(key)
        if isinstance(value, dict):
            children.extend(value.values())
    for key in SCHEMA_ONE_KEYWORDS:
        value = schema.get(key)
        if isinstance(value, (dict, bool)):
            children.append(value)
    for key in SCHEMA_MANY_KEYWORDS:
        value = schema.get(key)
        if isinstance(value, list):
            children.extend(value)
    parts = [schema_metrics(child, depth + 1) for child in children]
    return max([depth, *(item[0] for item in parts)]), 1 + sum(item[1] for item in parts)


def report(errors, suffix=None, warnings=None):
    warnings = warnings or []
    if errors:
        print(f'spec_lint: {len(errors)} errors:', file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        if warnings:
            print(f'spec_lint: {len(warnings)} Warnings:', file=sys.stderr)
            for warning in warnings:
                print(f"  - {warning}", file=sys.stderr)
        return 1
    if warnings:
        print(f'spec_lint: {len(warnings)} Warnings:', file=sys.stderr)
        for warning in warnings:
            print(f"  - {warning}", file=sys.stderr)
    print("spec_lint: OK" if suffix is None else f"spec_lint: OK ({suffix})")
    return 0


def usage():
    print(
        'Usage:\n  python3 spec_lint.py <revision_dir> [--allow-missing] [--coverage --write|--check]\n  python3 spec_lint.py --keywords-check <schema.json> [--list A|B]\n  python3 spec_lint.py --legacy-check <revision_dir>\n  python3 spec_lint.py --fixtures-check <fixtures_root>\n  python3 spec_lint.py --namespace-inventory <revision_dir>\n  python3 spec_lint.py --namespace-inventory-selftest\n  python3 spec_lint.py --actionable-description-selftest <revision_dir>\n  python3 spec_lint.py --schema-values-selftest <revision_dir>\n  python3 spec_lint.py --driver-state-selftest <fixtures_root>\n  python3 spec_lint.py --observational-carriers-check|--observational-carriers-selftest <fixtures_root>\n  python3 spec_lint.py --behavior-executability-check <fixtures_root>\n  python3 spec_lint.py --gate-b-remediation-write|--gate-b-remediation-check <fixtures_root>',
        file=sys.stderr,
    )
    return 2
