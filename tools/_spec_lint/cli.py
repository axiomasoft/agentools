"""CLI runners and entrypoint for spec_lint."""

from __future__ import annotations

import sys
from pathlib import Path

from tools._spec_lint.artifacts import (
    check_fixtures,
    check_fixtures_format,
    run_behavior_executability_check,
    run_gate_b_remediation_check,
    run_gate_b_remediation_write,
)
from tools._spec_lint.common import load_json, report, resolve_profile, usage
from tools._spec_lint.constants import REVISION_PROFILES
from tools._spec_lint.coverage import (
    apply_coverage_mode,
    check_traceability,
    namespace_inventory_selftest,
    run_actionable_description_selftest,
    run_driver_state_selftest,
    run_namespace_inventory,
    run_observational_carriers_check,
    run_observational_carriers_selftest,
)
from tools._spec_lint.schemas import (
    check_actionable_description_profile,
    check_coverage_matrix,
    check_coverage_tables,
    check_description_no_norm,
    check_enum_single_defs,
    check_error_code_registry,
    check_examples_structural,
    check_json_blocks,
    check_keyword_lists,
    check_keywords,
    check_legacy_lexicon,
    check_lifecycle_event_contract,
    check_markdown_links,
    check_open_enum_contracts,
    check_refs_offline,
    check_required_docs,
    check_rule_lines,
    check_schemas,
    run_schema_values_selftest,
)


def run_keywords_check(schema_path, list_name):
    """Точечный прогон одного файла схемы. Список берётся ЯВНО: по умолчанию B —
    `B = A ∪ {закрытие}`, то есть самый широкий список, применимый к файлу вне
    ревизии, у которого нет каталога-адреса. Выбранный список печатается, чтобы
    дефолт не был молчаливым; внутри ревизии список выбирает каталог, не этот флаг."""
    errors = []
    if not schema_path.is_file():
        print(f'Error: {schema_path} is not a file', file=sys.stderr)
        return 2
    data = load_json(schema_path, errors)
    if isinstance(data, dict):
        check_keywords(data, list_name, schema_path, errors)
    return report(errors, f'--keywords-check, List of {list_name}')


def run_legacy_check(revision_dir):
    errors = []
    try:
        profile = resolve_profile(revision_dir)
    except KeyError as exc:
        print(f'Error: {exc}', file=sys.stderr)
        return 2
    if not profile["legacy_terms"]:
        print(f'Error: Revision profile `{revision_dir.name}` does not normalize legacy vocabulary.', file=sys.stderr)
        return 2
    check_legacy_lexicon(revision_dir, profile, errors)
    return report(errors, f"--legacy-check, {revision_dir.name}")


def run_fixtures_check(fixtures_root):
    errors = []
    if not fixtures_root.is_dir():
        print(f'Error: {fixtures_root} is not a directory', file=sys.stderr)
        return 2
    rev = fixtures_root.resolve().name
    if rev not in REVISION_PROFILES:
        print(f'Error: unknown corpus revision {rev!r}', file=sys.stderr)
        return 2
    profile = REVISION_PROFILES[rev]
    check_fixtures_format(fixtures_root, profile, errors)
    return report(errors, f"--fixtures-check, {fixtures_root}")


def main():
    args = sys.argv[1:]

    if args == ["--namespace-inventory-selftest"]:
        return namespace_inventory_selftest()

    if "--actionable-description-selftest" in args:
        try:
            target = Path(args[args.index("--actionable-description-selftest") + 1])
        except IndexError:
            return usage()
        return run_actionable_description_selftest(target)

    if "--schema-values-selftest" in args:
        try:
            target = Path(args[args.index("--schema-values-selftest") + 1])
        except IndexError:
            return usage()
        return run_schema_values_selftest(target)

    if "--driver-state-selftest" in args:
        try:
            target = Path(args[args.index("--driver-state-selftest") + 1])
        except IndexError:
            return usage()
        return run_driver_state_selftest(target)

    if "--observational-carriers-check" in args or "--observational-carriers-selftest" in args:
        mode = "--observational-carriers-check" if "--observational-carriers-check" in args else "--observational-carriers-selftest"
        try:
            target = Path(args[args.index(mode) + 1])
        except IndexError:
            return usage()
        return run_observational_carriers_check(target) if mode.endswith("check") else run_observational_carriers_selftest(target)

    if "--behavior-executability-check" in args:
        try:
            target = Path(args[args.index("--behavior-executability-check") + 1])
        except IndexError:
            return usage()
        return run_behavior_executability_check(target)

    if "--gate-b-remediation-write" in args or "--gate-b-remediation-check" in args:
        mode = "--gate-b-remediation-write" if "--gate-b-remediation-write" in args else "--gate-b-remediation-check"
        try:
            target = Path(args[args.index(mode) + 1])
        except IndexError:
            return usage()
        return run_gate_b_remediation_write(target) if mode.endswith("write") else run_gate_b_remediation_check(target)

    if "--namespace-inventory" in args:
        try:
            target = Path(args[args.index("--namespace-inventory") + 1])
        except IndexError:
            return usage()
        return run_namespace_inventory(target)

    if "--fixtures-check" in args:
        try:
            target = Path(args[args.index("--fixtures-check") + 1])
        except IndexError:
            return usage()
        return run_fixtures_check(target)

    if "--keywords-check" in args or "--legacy-check" in args:
        mode = "--keywords-check" if "--keywords-check" in args else "--legacy-check"
        try:
            target = Path(args[args.index(mode) + 1])
        except IndexError:
            return usage()
        if mode == "--keywords-check":
            list_name = "B"
            if "--list" in args:
                try:
                    list_name = args[args.index("--list") + 1].upper()
                except IndexError:
                    return usage()
                if list_name not in ("A", "B"):
                    print(f'Error: --list requires A or B, but received {list_name!r}', file=sys.stderr)
                    return 2
            return run_keywords_check(target, list_name)
        if not target.is_dir():
            print(f'Error: {target} is not a directory', file=sys.stderr)
            return 2
        return run_legacy_check(target)

    allow_missing = "--allow-missing" in args
    coverage_mode = "--coverage" in args
    coverage_write = "--write" in args
    coverage_check = "--check" in args
    if (coverage_write or coverage_check) and not coverage_mode:
        return usage()
    if coverage_mode and coverage_write == coverage_check:
        return usage()
    positional = [a for a in args if not a.startswith("--")]
    if len(positional) != 1:
        return usage()
    revision_dir = Path(positional[0])
    if not revision_dir.is_dir():
        print(f'Error: {revision_dir} is not a directory', file=sys.stderr)
        return 2
    try:
        profile = resolve_profile(revision_dir)
    except KeyError as exc:
        print(f'Error: {exc}', file=sys.stderr)
        return 2
    if coverage_mode and revision_dir.resolve().name != "v1":
        print('Error: `--coverage` is only supported for revision v1.', file=sys.stderr)
        return 2

    errors = []
    warnings = []
    check_required_docs(revision_dir, profile, allow_missing, errors)
    check_schemas(revision_dir, profile, errors)
    check_markdown_links(revision_dir, errors)
    check_json_blocks(revision_dir, errors)
    check_fixtures(revision_dir, profile, errors)

    if profile["enum_single_defs"]:
        check_enum_single_defs(revision_dir, profile, errors)
        definitions = check_open_enum_contracts(revision_dir, errors)
        check_lifecycle_event_contract(revision_dir, errors, definitions)
        check_error_code_registry(revision_dir, errors)
    if profile["description_no_norm"]:
        check_description_no_norm(revision_dir, profile, errors)
    if profile.get("actionable_description"):
        check_actionable_description_profile(revision_dir, profile, errors)
    if profile["refs_offline"]:
        check_refs_offline(revision_dir, profile, errors)
    if profile["keyword_lists"]:
        check_keyword_lists(revision_dir, profile, errors)
    if profile["rule_line_re"] is not None:
        check_rule_lines(revision_dir, profile, errors)
    if profile["examples_structural"]:
        check_examples_structural(revision_dir, profile, errors)
    if profile["legacy_terms"]:
        check_legacy_lexicon(revision_dir, profile, errors)
    if profile["coverage_required"]:
        check_coverage_tables(revision_dir, profile, errors)
    if profile["coverage_matrix"]:
        check_coverage_matrix(revision_dir, profile, errors)

    if profile.get("fixtures_multi_class"):
        rules, coverage = check_traceability(revision_dir, profile, errors, warnings)
        if coverage_mode and rules:
            apply_coverage_mode(revision_dir, rules, coverage, errors, coverage_write, coverage_check)

    return report(errors, warnings=warnings)
