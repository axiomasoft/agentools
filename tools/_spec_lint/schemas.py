"""Schema, enum, lifecycle, error-code, rule-line, example, and legacy-lexicon checks."""

from __future__ import annotations

import json
import re
import sys

from tools._spec_lint.common import (
    iter_schema_nodes,
    load_json,
    report,
    resolve_profile,
    revision_schema_files,
    schema_metrics,
)
from tools._spec_lint.constants import (
    COVERAGE_HEADING,
    COVERAGE_LABEL_RE,
    COVERAGE_MATRIX_2026_08,
    COVERAGE_MATRIX_2026_09,
    COVERAGE_ROW_RE,
    ERROR_CODE_TABLE_HEADER,
    EXAMPLE_COMMENT_RE,
    EXPECTED_SCHEMA_DIALECT,
    JSON_BLOCK_RE,
    KEYWORDS_FORBIDDEN_ALWAYS,
    KEYWORDS_FORBIDDEN_LIST_A,
    LEGACY_FENCE_DOC,
    LEGACY_FENCE_END,
    LEGACY_FENCE_START,
    MAX_SCHEMA_DEPTH,
    MAX_SCHEMA_SUBSCHEMAS,
    MD_LINK_RE,
    RFC2119_WORDS_RE,
)


def check_required_docs(revision_dir, profile, allow_missing, errors):
    if allow_missing:
        return
    for name in profile["required_docs"]:
        if not (revision_dir / name).is_file():
            errors.append(f'The following mandatory document is missing: {name}')


def check_schemas(revision_dir, profile, errors):
    base = profile["schema_id_base"]
    for schema_file, list_name in revision_schema_files(revision_dir, profile):
        data = load_json(schema_file, errors)
        if data is None:
            continue
        if not isinstance(data, dict):
            errors.append(f'{schema_file}: The root of the schema must be an object.')
            continue
        schema_dialect = data.get("$schema")
        if schema_dialect != EXPECTED_SCHEMA_DIALECT:
            errors.append(
                f"{schema_file}: The schema must be '{EXPECTED_SCHEMA_DIALECT}', obtained {schema_dialect!r}"
            )
        prefix = base + ("authoring/" if list_name == "B" else "")
        expected_id = f"{prefix}{schema_file.name}"
        actual_id = data.get("$id")
        if actual_id != expected_id:
            errors.append(
                f'{schema_file}: The value of `{expected_id}` must be `{actual_id!r}`, and it was obtained.'
            )
        if profile.get("fixtures_multi_class"):
            try:
                depth, count = schema_metrics(data)
            except TypeError as exc:
                errors.append(f"{schema_file}: {exc}")
            else:
                if depth > MAX_SCHEMA_DEPTH:
                    errors.append(
                        f'{schema_file}: schema depth {depth} exceeds maximum {MAX_SCHEMA_DEPTH}'
                    )
                if count > MAX_SCHEMA_SUBSCHEMAS:
                    errors.append(
                        f'{schema_file}: subschema count {count} exceeds maximum {MAX_SCHEMA_SUBSCHEMAS}'
                    )


def check_markdown_links(revision_dir, errors):
    revision_root = revision_dir.resolve()
    for md_file in sorted(revision_dir.glob("*.md")):
        text = md_file.read_text(encoding="utf-8")
        for match in MD_LINK_RE.finditer(text):
            target = match.group(1).strip()
            if not target or target.startswith(("http://", "https://", "#", "mailto:")):
                continue
            path_part = target.split("#", 1)[0]
            if not path_part:
                continue
            resolved = (md_file.parent / path_part).resolve()
            try:
                resolved.relative_to(revision_root)
            except ValueError:
                # ссылка выходит за пределы ревизии — не наша забота
                continue
            if not resolved.exists():
                errors.append(f'{md_file}: Broken link to {target!r}')


def iter_example_blocks(revision_dir):
    """Отдаёт (md-файл, номер блока, имя схемы|None, текст json). Один разбор
    markdown на две проверки — синтаксис блока и его структурную сверку."""
    for md_file in sorted(revision_dir.glob("*.md")):
        text = md_file.read_text(encoding="utf-8")
        for i, match in enumerate(JSON_BLOCK_RE.finditer(text), start=1):
            block = match.group(1)
            lines = block.split("\n", 1)
            example_match = EXAMPLE_COMMENT_RE.match(lines[0].strip())
            if example_match:
                yield md_file, i, example_match.group(1), (lines[1] if len(lines) > 1 else "")
            else:
                yield md_file, i, None, block


def check_json_blocks(revision_dir, errors):
    schema_dir = revision_dir / "schema"
    for md_file, index, schema_name, json_text in iter_example_blocks(revision_dir):
        if schema_name is not None and not (schema_dir / schema_name).is_file():
            errors.append(
                f'{md_file}: The JSON block #{index} references a non-existent schema {schema_name!r}'
            )
        try:
            json.loads(json_text)
        except json.JSONDecodeError as exc:
            errors.append(f'{md_file}: The JSON block #{index} is invalid ({exc})')


def _spec_ref_exists(ref, docs_corpus):
    """Маркер (напр. 'LC-T13') MUST существовать в текстах нормативных доков как точное
    вхождение (границы — не буква/цифра/дефис), а не как подстрока внутри другого
    маркера (иначе 'LC-1' ложно совпал бы внутри 'LC-15')."""
    pattern = re.compile(r"(?<![A-Za-z0-9-])" + re.escape(ref) + r"(?![A-Za-z0-9-])")
    return pattern.search(docs_corpus) is not None


def _enumeration_values(node):
    """Перечисление узла в нормализованном виде либо None. Две формы: голый `enum`
    и обязательная для расширяемых словарей форма `oneOf` из `const`-веток
    (`DR-01` §E2) — обе описывают ОДНО множество значений и потому сравнимы."""
    if isinstance(node.get("enum"), list) and node["enum"]:
        values = node["enum"]
    elif isinstance(node.get("oneOf"), list) and node["oneOf"]:
        # Ветвь-fallback (`{type: string, pattern: …}`) в подсчёт не входит: она не
        # значение перечисления, а точка расширения (`DR-01` §E2).
        consts = [b["const"] for b in node["oneOf"] if isinstance(b, dict) and "const" in b]
        if len(consts) < 2:
            return None
        values = consts
    else:
        return None
    try:
        return tuple(sorted(json.dumps(v, sort_keys=True) for v in values))
    except TypeError:
        return None


def check_enum_single_defs(revision_dir, profile, errors):
    """anti-regression №1: одно перечисление — один узел `$defs`, подключаемый
    `$ref`. Инлайн-дубль ловится сравнением НОРМАЛИЗОВАННЫХ множеств значений:
    именно так `StepStartedPayload.kind` разъехался со `StepKind` при двух определениях одного поля."""
    inline = {}
    defined = {}
    for schema_file, _ in revision_schema_files(revision_dir, profile):
        data = load_json(schema_file, errors)
        if not isinstance(data, dict):
            continue
        for path, node in iter_schema_nodes(data):
            values = _enumeration_values(node)
            if values is None:
                continue
            target = defined if "/$defs/" in path else inline
            target.setdefault(values, []).append(f"{schema_file}:{path}")

    for values, places in sorted(inline.items()):
        if len(places) > 1:
            errors.append(
                f"enumeration {list(values)} appears inline {len(places)} times ({', '.join(places)}) and must use one $defs node (anti-regression #1)"
            )
        elif values in defined:
            errors.append(
                f'The `{list(values)}` is declared both in `$defs` ({defined[values][0]}) and inline ({places[0]}) – the inline copy must be a `$ref` (anti-regression #1).'
            )


OPEN_ENUM_CORE_KEYS = frozenset(("const", "description"))


OPEN_ENUM_FALLBACK_KEYS = frozenset(("type", "minLength", "pattern", "not", "description"))


OPEN_ENUM_NOT_FORMS = (frozenset(("enum",)), frozenset(("pattern",)))


OPEN_ENUM_DEFINITION_KEYS = frozenset(("description", "oneOf"))


OPEN_ENUM_COMBINATORS = ("oneOf", "anyOf", "allOf")


OPEN_ENUM_INVENTORY = frozenset(
    (
        ("audit-event.json", "AuditEventKind"),
        ("clarification.json", "ResultType"),
        ("decision-audit.json", "Decision"),
        ("error.json", "ErrorCode"),
        ("error.json", "ErrorCategory"),
        ("lifecycle-event.json", "ActorType"),
        ("lifecycle-event.json", "EventKind"),
        ("side-effect.json", "SideEffect"),
        ("side-effect.json", "Confirmation"),
        ("task-binding.json", "StatusChannel"),
        ("task-binding.json", "TaskStatus"),
        ("tool-descriptor.json", "ContentOrigin"),
    )
)


def _looks_like_open_string_definition(definition):
    """Находит незарегистрированный string candidate без доверия к `oneOf`."""
    if not isinstance(definition, dict):
        return False
    for keyword in OPEN_ENUM_COMBINATORS:
        variants = definition.get(keyword)
        if not isinstance(variants, list):
            continue
        if any(
            isinstance(branch, dict)
            and (isinstance(branch.get("const"), str) or branch.get("type") == "string")
            for branch in variants
        ):
            return True
    return False


def _format_open_enum_key(key):
    schema_name, definition_name = key
    return f"{schema_name}#/$defs/{definition_name}"


def _check_open_enum_inventory(observed, errors):
    """Exact-set gate: carrier нельзя потерять или добавить эвристикой."""
    missing = sorted(OPEN_ENUM_INVENTORY - set(observed))
    unexpected = sorted(set(observed) - OPEN_ENUM_INVENTORY)
    if missing:
        errors.append(
            "open-enum inventory missing: "
            + ", ".join(_format_open_enum_key(key) for key in missing)
        )
    if unexpected:
        errors.append(
            "open-enum inventory unexpected: "
            + ", ".join(_format_open_enum_key(key) for key in unexpected)
        )


def _open_string_definitions(revision_dir, errors):
    """Возвращает exact inventory extensible `$defs` как полные definitions.

    Производные authoring-схемы не второй источник: published-схемы проверяет
    этот gate, а `close_schema.py --check` доказывает точное наследование.
    Registry lookup не зависит от shape, поэтому `oneOf` нельзя убрать из gate.
    """
    schema_dir = revision_dir / "schema"
    observed = set()
    definitions = []
    for schema_file in sorted(schema_dir.glob("*.json")):
        data = load_json(schema_file, errors)
        if not isinstance(data, dict):
            continue
        defs = data.get("$defs")
        if not isinstance(defs, dict):
            continue
        for name, definition in defs.items():
            key = (schema_file.name, name)
            if key in OPEN_ENUM_INVENTORY:
                observed.add(key)
                definitions.append((schema_file, f"#/$defs/{name}", name, definition))
            elif _looks_like_open_string_definition(definition):
                observed.add(key)
    _check_open_enum_inventory(observed, errors)
    yield from definitions


def _check_open_string_definition(schema_file, pointer, name, definition, errors):
    """Fail-closed проверяет внешний carrier и каждую ветвь канона D147."""
    location = f"{schema_file}{pointer}"
    if not isinstance(definition, dict):
        errors.append(f'{location}: The definition of an open enum must be an object.')
        return [], []

    unknown = sorted(set(definition) - OPEN_ENUM_DEFINITION_KEYS)
    missing = sorted(OPEN_ENUM_DEFINITION_KEYS - set(definition))
    if unknown:
        errors.append(f"{location}: unknown definition keywords: {', '.join(unknown)}")
    if missing:
        errors.append(f"{location}: missing required definition keywords: {', '.join(missing)}")
    if not isinstance(definition.get("description"), str):
        errors.append(f'{location}: The definition must have a string description.')
    variants = definition.get("oneOf")
    if not isinstance(variants, list):
        errors.append(f'{location}: The `oneOf` definition must be a list.')
        return [], []

    core_branches = []
    fallbacks = []
    for index, branch in enumerate(variants):
        branch_location = f"{location}/oneOf/{index}"
        if not isinstance(branch, dict):
            errors.append(f'{branch_location}: The branch must be an object, and {type(branch).__name__} must be obtained.')
            continue
        if "const" in branch:
            if not isinstance(branch["const"], str):
                errors.append(f'{branch_location}: The `core const` variable must be of type string.')
                continue
            unknown = sorted(set(branch) - OPEN_ENUM_CORE_KEYS)
            if unknown:
                errors.append(f"{branch_location}: The core branch contains unknown keywords: {', '.join(unknown)}")
                continue
            if not isinstance(branch.get("description"), str):
                errors.append(f'{branch_location}: The core branch must have a string description.')
                continue
            core_branches.append(branch)
            continue

        if branch.get("type") != "string":
            errors.append(f'{branch_location}: A non-string branch that deviates from the canonical open-enum shape.')
            continue
        unknown = sorted(set(branch) - OPEN_ENUM_FALLBACK_KEYS)
        if unknown:
            errors.append(f"{branch_location}: The `fallback` mechanism contains unrecognized keywords: {', '.join(unknown)}")
            continue
        if not isinstance(branch.get("description"), str):
            errors.append(f'{branch_location}: The fallback must have a string description.')
        if "minLength" in branch and (isinstance(branch["minLength"], bool) or not isinstance(branch["minLength"], int) or branch["minLength"] < 1):
            errors.append(f'{branch_location}: The minimum length must be an integer greater than or equal to 1.')
        if "pattern" in branch and not isinstance(branch["pattern"], str):
            errors.append(f'{branch_location}: The fallback pattern must be a string.')
        if "not" in branch:
            not_node = branch["not"]
            if not isinstance(not_node, dict) or frozenset(not_node) not in OPEN_ENUM_NOT_FORMS:
                errors.append(f'{branch_location}/not: Only the `not.enum` or `not.pattern` form is allowed.')
            elif "enum" in not_node and (not isinstance(not_node["enum"], list) or not all(isinstance(value, str) for value in not_node["enum"])):
                errors.append(f'{branch_location}/not/enum: must be a list of core string values.')
            elif "pattern" in not_node and not isinstance(not_node["pattern"], str):
                errors.append(f'{branch_location}/not/pattern: must be a string')
        if "pattern" not in branch and "not" not in branch:
            errors.append(f'{branch_location}: The `fallback` mechanism must be limited to either a pattern or a `not.enum`.')
        fallbacks.append(branch)

    core_values = [branch["const"] for branch in core_branches]
    if not core_values:
        errors.append(f'{location}: The extensible string `$defs` must have a `string` core and `const` branches.')
    elif len(set(core_values)) != len(core_values):
        errors.append(f'{location}: The core constant values are repeated: {core_values}')
    if len(fallbacks) != 1:
        errors.append(f'{location}: Extensible string `$defs` must have exactly one string fallback, which was found in {len(fallbacks)}.')
    elif core_values and isinstance(fallbacks[0].get("not"), dict) and "enum" in fallbacks[0]["not"]:
        excluded = fallbacks[0]["not"]["enum"]
        if excluded != core_values:
            errors.append(f'{location}: The `not.enum` must exactly replicate the core set in the specified order.')

    return core_branches, fallbacks


def check_open_enum_contracts(revision_dir, errors):
    """Fail-closed проверяет полный shape каждого extensible string `$defs`."""
    definitions = list(_open_string_definitions(revision_dir, errors))
    for schema_file, pointer, name, definition in definitions:
        _check_open_string_definition(schema_file, pointer, name, definition, errors)
    return definitions


LIFECYCLE_EVENT_LIST_PREFIX = '**Event kinds.** '


LIFECYCLE_EVENT_LIST_RE = re.compile(r"^`[a-z][a-z0-9_]*`(?:, `[a-z][a-z0-9_]*`)*\.$")


def lifecycle_markdown_event_names(revision_dir, errors):
    """Извлекает единственный канонический перечень событий из документа `03`."""
    document = revision_dir / "03_action-lifecycle.md"
    try:
        lines = document.read_text(encoding="utf-8").splitlines()
    except OSError as exc:
        errors.append(f'{document}: The canonical list of `EventKind` is unavailable ({exc}).')
        return None

    headings = [index for index, line in enumerate(lines) if line.startswith(LIFECYCLE_EVENT_LIST_PREFIX)]
    if len(headings) != 1:
        errors.append(
            f"{document}: The canonical list of `EventKind` must consist of exactly one line: `'Event Types.'`"
        )
        return None

    start = headings[0]
    items = [lines[start].removeprefix(LIFECYCLE_EVENT_LIST_PREFIX)]
    for line in lines[start + 1:]:
        if not line.startswith("`"):
            break
        items.append(line)
    items_text = " ".join(items)
    if not LIFECYCLE_EVENT_LIST_RE.fullmatch(items_text):
        errors.append(
            f'{document}: The canonical list of `EventKind` must be a comma-separated list of backticks-enclosed names.'
        )
        return None

    names = re.findall(r"`([a-z][a-z0-9_]*)`", items_text)
    if len(names) != len(set(names)):
        errors.append(f'{document}: The canonical list of `EventKind` contains the following duplicate: {names}')
        return None
    return set(names)


def event_kind_schema_names(definitions, errors):
    """Возвращает core-имена `EventKind`; fallback намеренно не является core-значением."""
    entries = [entry for entry in definitions if entry[2] == "EventKind"]
    if len(entries) != 1:
        errors.append(f'schema-values: The `$defs.EventKind` definition must be found exactly once in a published schema. Found {len(entries)}')
        return None
    definition = entries[0][3]
    variants = definition.get("oneOf", []) if isinstance(definition, dict) else []
    return {
        branch["const"]
        for branch in variants
        if isinstance(branch, dict) and isinstance(branch.get("const"), str)
    }


def check_lifecycle_event_contract(revision_dir, errors, definitions=None):
    """Сверяет единственные носители core EventKind в обе стороны."""
    markdown_names = lifecycle_markdown_event_names(revision_dir, errors)
    if definitions is None:
        definitions = list(_open_string_definitions(revision_dir, errors))
    schema_names = event_kind_schema_names(definitions, errors)
    if markdown_names is None or schema_names is None:
        return

    missing_in_schema = sorted(markdown_names - schema_names)
    missing_in_markdown = sorted(schema_names - markdown_names)
    if missing_in_schema:
        errors.append(f"lifecycle EventKind missing_in_schema: {', '.join(missing_in_schema)}")
    if missing_in_markdown:
        errors.append(f"lifecycle EventKind missing_in_markdown: {', '.join(missing_in_markdown)}")


def run_schema_values_selftest(revision_dir):
    """Адресный Draft 2020-12 selftest P4.14 с явной test-зависимостью."""
    if not revision_dir.is_dir():
        print(f'Error: {revision_dir} is not a directory', file=sys.stderr)
        return 2
    try:
        resolve_profile(revision_dir)
    except KeyError as exc:
        print(f'Error: {exc}', file=sys.stderr)
        return 2
    try:
        from jsonschema import Draft202012Validator
    except ImportError:
        print('Error: prerequisite `python-jsonschema` (Draft202012Validator) is not available.', file=sys.stderr)
        return 2

    errors = []
    definitions = list(_open_string_definitions(revision_dir, errors))
    checked = []
    for schema_file, pointer, name, definition in definitions:
        core_branches, fallbacks = _check_open_string_definition(
            schema_file, pointer, name, definition, errors
        )
        variants = definition.get("oneOf", []) if isinstance(definition, dict) else []
        checked.append(
            (schema_file, pointer, name, definition, variants, core_branches, fallbacks)
        )

    required = {"ResultType", "StatusChannel", "TaskStatus"}
    found = {name for _, _, name, _ in definitions}
    missing = sorted(required - found)
    if missing:
        errors.append(f"schema-values selftest: missing regression $defs: {', '.join(missing)}")

    check_lifecycle_event_contract(revision_dir, errors, definitions)

    for schema_file, pointer, name, definition, _variants, core_branches, fallbacks in checked:
        if not core_branches or len(fallbacks) != 1:
            continue
        try:
            oracle_definition = json.loads(json.dumps(definition, ensure_ascii=False))
            Draft202012Validator.check_schema(oracle_definition)
            validator = Draft202012Validator(oracle_definition)
        except Exception as exc:
            errors.append(f'{schema_file}{pointer}: The draft 202012Validator did not accept the schema ({exc}).')
            continue
        core_values = [branch["const"] for branch in core_branches]
        if any(not validator.is_valid(value) for value in core_values):
            errors.append(f'{schema_file}{pointer}: Oracle rejected the core probe.')
        vendor_candidates = ("crm.custom", "crm.custom.value", "vendor.extension", "vendor.extension.value")
        vendor = next((candidate for candidate in vendor_candidates if validator.is_valid(candidate)), None)
        if vendor is None:
            errors.append(f'{schema_file}{pointer}: The Oracle did not accept any vendor probes.')
        if validator.is_valid(""):
            errors.append(f'{schema_file}{pointer}: oracle accepted an empty string')
        if not errors:
            print(f"schema values: {name}: core accepted, vendor accepted, empty rejected")

    # Branch-мутации P3.24 и outer-shape мутации P4.14 имеют независимые
    # verdicts: Draft показывает семантику, structural/inventory gate — shape.
    result_type = next((entry for entry in checked if entry[2] == "ResultType"), None)
    if result_type is None:
        errors.append('schema-values selftest: The `$defs.ResultType` definition was not found for mutation probes.')
    else:
        schema_file, pointer, name, definition, _, _, _ = result_type
        if isinstance(definition, dict) and isinstance(definition.get("oneOf"), list):
            max_length_definition = json.loads(json.dumps(definition, ensure_ascii=False))
            max_length_variants = max_length_definition["oneOf"]
            max_length_fallback = next(
                (
                    branch
                    for branch in max_length_variants
                    if isinstance(branch, dict)
                    and branch.get("type") == "string"
                    and "const" not in branch
                ),
                None,
            )
            if max_length_fallback is None:
                errors.append('schema-values selftest: No fallback `ResultType` found for `maxLength` mutation')
            else:
                max_length_fallback["maxLength"] = 1
                structural_errors = []
                _check_open_string_definition(
                    schema_file, pointer, name, max_length_definition, structural_errors
                )
                oracle_rejects_vendor = not Draft202012Validator(max_length_definition).is_valid(
                    "vendor.extension"
                )
                if not oracle_rejects_vendor:
                    errors.append('schema-values selftest: maxLength mutation oracle accepted from vendor.extension')
                if not structural_errors:
                    errors.append('schema-values selftest: maxLength mutation structural gate: no deviation')
                if oracle_rejects_vendor and structural_errors:
                    print("schema values mutation maxLength: oracle vendor reject; structural reject")

            integer_definition = json.loads(json.dumps(definition, ensure_ascii=False))
            integer_definition["oneOf"].append({"type": "integer"})
            structural_errors = []
            _check_open_string_definition(
                schema_file, pointer, name, integer_definition, structural_errors
            )
            oracle_accepts_integer = Draft202012Validator(integer_definition).is_valid(7)
            if not oracle_accepts_integer:
                errors.append('schema-values selftest: extra integer branch oracle rejected 7')
            if not structural_errors:
                errors.append('schema-values selftest: The `extra integer branch structural gate` did not deviate.')
            if oracle_accepts_integer and structural_errors:
                print("schema values mutation extra integer branch: oracle integer accept; structural reject")

            outer_max_length = json.loads(json.dumps(definition, ensure_ascii=False))
            outer_max_length["maxLength"] = 1
            structural_errors = []
            _check_open_string_definition(
                schema_file, pointer, name, outer_max_length, structural_errors
            )
            oracle_rejects_vendor = not Draft202012Validator(outer_max_length).is_valid(
                "vendor.extension"
            )
            structural_rejects_keyword = any(
                'unknown definition keywords: maxLength' in error
                for error in structural_errors
            )
            if not oracle_rejects_vendor:
                errors.append('schema-values selftest: outer maxLength oracle accepted vendor.extension')
            if not structural_rejects_keyword:
                errors.append('schema-values selftest: outer maxLength structural gate: no deviation detected')
            if oracle_rejects_vendor and structural_rejects_keyword:
                print("schema values mutation outer maxLength: oracle vendor reject; structural reject")

    content_origin = next((entry for entry in checked if entry[2] == "ContentOrigin"), None)
    if content_origin is None:
        errors.append('schema-values selftest: The `allOf` mutation does not find the `$defs.ContentOrigin` definition.')
    else:
        schema_file, pointer, name, definition, _, _, _ = content_origin
        if isinstance(definition, dict) and isinstance(definition.get("oneOf"), list):
            all_of_definition = json.loads(json.dumps(definition, ensure_ascii=False))
            all_of_definition["allOf"] = all_of_definition.pop("oneOf")
            structural_errors = []
            _check_open_string_definition(
                schema_file, pointer, name, all_of_definition, structural_errors
            )
            validator = Draft202012Validator(all_of_definition)
            oracle_rejects_core = not validator.is_valid("model")
            oracle_rejects_vendor = not validator.is_valid("vendor.extension")
            structural_rejects_shape = any(
                'unknown definition keywords: allOf' in error
                for error in structural_errors
            ) and any(
                'missing required definition keywords: oneOf' in error
                for error in structural_errors
            )
            if not oracle_rejects_core or not oracle_rejects_vendor:
                errors.append('schema-values selftest: oneOf → allOf oracle rejected core+vendor')
            if not structural_rejects_shape:
                errors.append('schema-values selftest: oneOf → allOf structural gate did not deviate shape')
            if oracle_rejects_core and oracle_rejects_vendor and structural_rejects_shape:
                print("schema values mutation oneOf→allOf: oracle core+vendor reject; structural reject")

    inventory_errors = []
    removed_key = ("tool-descriptor.json", "ContentOrigin")
    _check_open_enum_inventory(OPEN_ENUM_INVENTORY - {removed_key}, inventory_errors)
    if not any(
        "open-enum inventory missing: tool-descriptor.json#/$defs/ContentOrigin" in error
        for error in inventory_errors
    ):
        errors.append('The `schema-values` `selftest: inventory removal gate` did not detect `ContentOrigin`.')
    else:
        print("schema values mutation inventory removal: missing ContentOrigin rejected")

    event_kind = next((entry for entry in definitions if entry[2] == "EventKind"), None)
    if event_kind is None:
        errors.append('schema-values selftest: The `$defs.EventKind` definition was not found for the negative probe.')
    else:
        schema_file, pointer, name, definition = event_kind
        variants = definition.get("oneOf", []) if isinstance(definition, dict) else []
        broken_core = [
            branch for branch in variants
            if not (isinstance(branch, dict) and branch.get("const") == "task_bound")
        ]
        negative_errors = []
        markdown_names = lifecycle_markdown_event_names(revision_dir, negative_errors)
        if markdown_names is not None:
            missing_in_schema = sorted(
                markdown_names - {
                    branch["const"] for branch in broken_core
                    if isinstance(branch, dict) and isinstance(branch.get("const"), str)
                }
            )
            if missing_in_schema:
                negative_errors.append(
                    f"lifecycle EventKind missing_in_schema: {', '.join(missing_in_schema)}"
                )
        if not any("missing_in_schema: task_bound" in error for error in negative_errors):
            errors.append('schema-values selftest: negative EventKind probe did not detect missing_in_schema: task_bound')

    return report(
        errors,
        "schema values: exact inventory=12; full definitions Draft-valid; core=1, vendor=fallback, empty=rejected; lifecycle markdown=schema; branch+outer+inventory negatives=rejected",
    )


def check_error_code_registry(revision_dir, errors):
    """Сверяет таблицу IDE-31 с published ErrorCode без второго словаря в коде."""
    document = revision_dir / "09_idempotency-errors.md"
    schema_file = revision_dir / "schema/error.json"
    text = document.read_text(encoding="utf-8")
    table_start = text.find(ERROR_CODE_TABLE_HEADER)
    if table_start == -1:
        errors.append(f'{document}: The canonical IDE-31 error code table was not found.')
        return

    table_codes = []
    for line in text[table_start:].splitlines()[2:]:
        if not line.startswith("|"):
            break
        cells = [cell.strip() for cell in line.split("|")[1:-1]]
        if len(cells) != 4:
            errors.append(f'{document}: The string in the IDE-31 table should contain four cells: {line}')
            continue
        code, category = cells[:2]
        if not (code.startswith("`") and code.endswith("`")):
            errors.append(f'{document}: The IDE-31 code must be enclosed in backticks: {code!r}')
            continue
        code = code[1:-1]
        parts = code.split(".")
        if not code.startswith("agentools."):
            errors.append(f'{document}: The code for IDE-31 must be part of the agentools package.: {code!r}')
        if len(parts) != 3 or parts[1] != category.strip("`"):
            errors.append(f'{document}: The category {category!r} is not compatible with the code {code!r}.')
        table_codes.append(code)

    duplicates = sorted({code for code in table_codes if table_codes.count(code) > 1})
    if duplicates:
        errors.append(f"{document}: Duplicate IDE-31 codes: {', '.join(duplicates)}")

    schema = load_json(schema_file, errors)
    try:
        variants = schema["$defs"]["ErrorCode"]["oneOf"]
    except (TypeError, KeyError):
        errors.append(f'{schema_file}: The `oneOf` pattern in `$defs/ErrorCode` was not found.')
        return
    enum_codes = [variant["const"] for variant in variants if isinstance(variant, dict) and isinstance(variant.get("const"), str)]
    missing_from_schema = sorted(set(table_codes) - set(enum_codes))
    missing_from_table = sorted(set(enum_codes) - set(table_codes))
    if missing_from_schema:
        errors.append(f"{schema_file}: IDE-31 codes are not present in ErrorCode: {', '.join(missing_from_schema)}")
    if missing_from_table:
        errors.append(f"{document}: The `ErrorCode` field contains codes outside the range IDE-31: {', '.join(missing_from_table)}")


def check_description_no_norm(revision_dir, profile, errors):
    """anti-regression №5: `description` схемы НЕ вводит норму. Норма живёт только в
    markdown-правиле с маркером — иначе носителей два и они расходятся молча."""
    for schema_file, _ in revision_schema_files(revision_dir, profile):
        data = load_json(schema_file, errors)
        if not isinstance(data, dict):
            continue
        for path, node in iter_schema_nodes(data):
            description = node.get("description")
            if not isinstance(description, str):
                continue
            found = RFC2119_WORDS_RE.findall(description)
            if found:
                errors.append(
                    f'{schema_file}:{path}: description contains normative keywords {sorted(set(found))}. Requirements belong in Markdown rules (anti-regression #5)'
                )


ACTIONABLE_DESCRIPTION_POSITIVE = (
    'Purpose: Returns a report.\nCall when: The user has requested a report.\nRequired arguments: period\nExample: `report_get({"period":"2026-07"})`'
)


ACTIONABLE_DESCRIPTION_NEGATIVE = (
    'Purpose: Returns a report.\nCall when: The user has requested a report.\nRequired arguments: period'
)


def check_actionable_description_profile(revision_dir, profile, errors):
    """D145 проверяет СТРУКТУРУ description, а не его длину или модельное качество.

    Паттерн published-схемы — единственный исполняемый носитель формы; линтер сверяет
    с ним производную authoring-схему и прогоняет минимальную positive/negative пару.
    """
    if not profile.get("actionable_description"):
        return

    patterns = []
    for relative in ("schema/tool-descriptor.json", "schema/authoring/tool-descriptor.json"):
        schema_file = revision_dir / relative
        data = load_json(schema_file, errors)
        try:
            pattern = data["properties"]["description"]["pattern"]
        except (TypeError, KeyError):
            errors.append(f'{schema_file}: The "properties/description" does not represent an actionable pattern.')
            continue
        if not isinstance(pattern, str) or not pattern:
            errors.append(f'{schema_file}: The actionable pattern must be a non-empty string.')
            continue
        patterns.append((schema_file, pattern))

    if len(patterns) != 2:
        return
    if patterns[0][1] != patterns[1][1]:
        errors.append(
            f'{patterns[1][0]}: The actionable pattern differs from the published schema {patterns[0][0]}.'
        )
        return
    try:
        compiled = re.compile(patterns[0][1])
    except re.error as exc:
        errors.append(f'{patterns[0][0]}: The specified pattern is not compilable: {exc}')
        return
    if compiled.search(ACTIONABLE_DESCRIPTION_POSITIVE) is None:
        errors.append(f'{patterns[0][0]}: The example of a positive action was rejected.')
    if compiled.search(ACTIONABLE_DESCRIPTION_NEGATIVE) is not None:
        errors.append(f'{patterns[0][0]}: The "actionable negative example" without Example has been accepted.')


def check_refs_offline(revision_dir, profile, errors):
    """anti-regression №6 + `DR-01` §E5: каждый `$ref` резолвится БЕЗ сети —
    внутрифайловый либо относительный на существующий файл ревизии."""
    for schema_file, _ in revision_schema_files(revision_dir, profile):
        data = load_json(schema_file, errors)
        if not isinstance(data, dict):
            continue
        for path, node in iter_schema_nodes(data):
            ref = node.get("$ref")
            if not isinstance(ref, str):
                continue
            if ref.startswith(("http://", "https://")):
                errors.append(
                    f'{schema_file}:{path}: network $ref {ref!r} is forbidden (automatic dereferencing, DR-01 §E5, SEP-2106)'
                )
                continue
            if ref.startswith("#"):
                continue
            target = (schema_file.parent / ref.split("#", 1)[0]).resolve()
            if not target.is_file():
                errors.append(f'{schema_file}:{path}: Reference {ref!r} cannot be resolved offline.')


def check_keywords(data, list_name, source, errors):
    """Ключевые слова схемы против Списка A (провод) или B (авторинг), `DR-02` §2–§3.

    Разница ровно в закрытии: A запрещает его целиком, B разрешает
    `unevaluatedProperties: false` на внешнем уровне композиции и
    `additionalProperties: false` в листовых подсхемах без `allOf`/`$ref`."""
    for path, node in iter_schema_nodes(data):
        for keyword in KEYWORDS_FORBIDDEN_ALWAYS:
            if keyword in node:
                errors.append(
                    f'{source}:{path}: The keyword {keyword!r} is prohibited (List {list_name}, DR-02 §2–§3)'
                )
        ref = node.get("$ref")
        if isinstance(ref, str) and ref.startswith(("http://", "https://")):
            errors.append(f'{source}:{path}: network $ref {ref!r} is forbidden (list {list_name})')

        has_composition = any(k in node for k in ("allOf", "anyOf", "oneOf", "$ref"))
        if list_name == "A":
            for keyword in KEYWORDS_FORBIDDEN_LIST_A:
                if keyword in node:
                    errors.append(
                        f'{source}:{path}: {keyword!r} is prohibited in the published scheme – the wire is exposed (List A, DR-01 §J9)'
                    )
            if node.get("additionalProperties") is False:
                errors.append(
                    f"""{source}:{path}: 'additionalProperties: false' is prohibited in the published schema – this violates the "must-ignore" rule (List A, DR-01 §E3/§E5)."""
                )
        else:
            if "unevaluatedProperties" in node and not has_composition:
                errors.append(
                    f"{source}:{path}: The use of `'unevaluatedProperties'` is only permitted at the top level of the composition (List B, DR-01 §E5)."
                )
            if node.get("additionalProperties") is False and has_composition:
                errors.append(
                    f'{source}:{path}: The `additionalProperties: false` constraint is only permitted in leaf schemas without `allOf/$ref` (List B, DR-01 §E5).'
                )


def check_keyword_lists(revision_dir, profile, errors):
    """Список выбирается КАТАЛОГОМ схемы, а не флагом: `schema/` — провод (A),
    `schema/authoring/` — авторинг (B)."""
    for schema_file, list_name in revision_schema_files(revision_dir, profile):
        if list_name is None:
            continue
        data = load_json(schema_file, errors)
        if isinstance(data, dict):
            check_keywords(data, list_name, schema_file, errors)


def check_rule_lines(revision_dir, profile, errors):
    """Грамматика нормативной строки (`research/02-…` §3): маркер + нормативное слово +
    РОВНО один уровень, всё в самой строке. anti-regression №3: уровень отдельной
    таблицей — второй носитель одного факта, из которого и родились `TCP-13` в двух
    уровнях сразу и `AU-20` без уровня."""
    rule_line_re = profile["rule_line_re"]
    prefixes = profile["rule_prefixes"]
    seen = {}
    for name in profile["required_docs"]:
        doc = revision_dir / name
        if not doc.is_file():
            continue
        own_prefix = prefixes[name]
        for lineno, line in enumerate(doc.read_text(encoding="utf-8").split("\n"), start=1):
            if not profile["rule_candidate_re"].match(line):
                continue
            match = rule_line_re.match(line)
            if not match:
                errors.append(
                    f"{doc}:{lineno}: rule line does not match the grammar '**<ID> (<WORD>, <Ln>[, Not testable: <reason>]).** <text>'"
                )
                continue
            rule_id = match.group("id")
            prefix = rule_id.split("-", 1)[0]
            if prefix != own_prefix:
                errors.append(
                    f'{doc}:{lineno}: The marker {rule_id} belongs to a document with the prefix {own_prefix!r} — a foreign prefix is prohibited (research/02-… §2)'
                )
            if rule_id in seen:
                errors.append(f'{doc}:{lineno}: duplicate rule identifier {rule_id} (already in {seen[rule_id]})')
            else:
                seen[rule_id] = f"{doc}:{lineno}"
            word = match.group("word")
            if word in ("MUST", "MUST NOT") and not match.group("text").strip():
                errors.append(
                    f'{doc}:{lineno}: The rule {rule_id} ({word}) results in an empty normative text (research/00-user-intent.md §3, paragraph 1).'
                )
            reason = match.group("reason")
            if reason is not None and not reason.strip():
                errors.append(
                    f"{doc}:{lineno}: rule {rule_id} has an empty 'Not testable:' reason. A silent SKIP is prohibited (DR-01 §J3)"
                )


def _schema_surface(schema, root):
    """Свойства и `required` схемы, собранные ЧЕРЕЗ композицию первого уровня
    (`allOf` + внутрифайловые `$ref`). Проверка объявлена структурной: полная
    валидация JSON Schema приходит с раннером фазы P6 (D14 — stdlib-only)."""
    properties = set()
    patterns = []
    required = set()
    seen_refs = set()

    def visit(node):
        if not isinstance(node, dict):
            return
        ref = node.get("$ref")
        if isinstance(ref, str) and ref.startswith("#/") and ref not in seen_refs:
            seen_refs.add(ref)
            target = root
            for part in ref[2:].split("/"):
                if isinstance(target, dict):
                    target = target.get(part.replace("~1", "/").replace("~0", "~"))
            visit(target)
        for key in ("properties", "patternProperties"):
            container = node.get(key)
            if isinstance(container, dict):
                if key == "properties":
                    properties.update(container)
                else:
                    patterns.extend(container)
        if isinstance(node.get("required"), list):
            required.update(r for r in node["required"] if isinstance(r, str))
        for branch in node.get("allOf", []) or []:
            visit(branch)

    visit(schema)
    return properties, patterns, required


def check_examples_structural(revision_dir, profile, errors):
    """anti-regression №2 «схема строже прозы»: пример, помеченный
    `// example: <файл схемы>`, сверяется со своей схемой структурно — каждый ключ
    верхнего уровня объявлен, каждое `required`-поле присутствует."""
    schema_dir = revision_dir / "schema"
    for md_file, index, schema_name, json_text in iter_example_blocks(revision_dir):
        if schema_name is None:
            continue
        schema_path = schema_dir / schema_name
        if not schema_path.is_file():
            continue  # отсутствие файла уже названо check_json_blocks
        schema = load_json(schema_path, errors)
        try:
            example = json.loads(json_text)
        except json.JSONDecodeError:
            continue  # невалидный JSON уже назван check_json_blocks
        if not isinstance(schema, dict) or not isinstance(example, dict):
            continue
        properties, patterns, required = _schema_surface(schema, schema)
        for key in sorted(example):
            if key in properties:
                continue
            if any(re.search(pattern, key) for pattern in patterns):
                continue
            errors.append(
                f'{md_file}: JSON block #{index}: key {key!r} is not declared in {schema_name} (structural check, anti-regression #2)'
            )
        for key in sorted(required - set(example)):
            errors.append(
                f'{md_file}: JSON block #{index}: required field {key!r} in the schema {schema_name} is missing in the example (structural validation)'
            )


def strip_legacy_fence(text):
    """Вырезает огороженный блок «Out of scope by design». Возвращает (текст, число
    блоков): без исключения гейт фазы («грепом не находится ни один legacy-термин»)
    противоречил бы требованию D20 НАЗВАТЬ запрещённое (D45)."""
    count = 0
    while True:
        start = text.find(LEGACY_FENCE_START)
        if start == -1:
            return text, count
        end = text.find(LEGACY_FENCE_END, start)
        if end == -1:
            return text, -1
        count += 1
        text = text[:start] + text[end + len(LEGACY_FENCE_END):]


def check_legacy_lexicon(revision_dir, profile, errors):
    """D20/D45: закрытый список легаси-терминов MCP запрещён во ВСЕХ документах
    ревизии, кроме одного огороженного блока в `00_overview.md`."""
    terms = profile["legacy_terms"]
    for md_file in sorted(revision_dir.glob("*.md")):
        text = md_file.read_text(encoding="utf-8")
        stripped, fences = strip_legacy_fence(text)
        if fences == -1:
            errors.append(f'{md_file}: The {LEGACY_FENCE_START} block is not closed.')
            continue
        if fences and md_file.name != LEGACY_FENCE_DOC:
            errors.append(
                f'{md_file}: The legacy lexicon must be contained within a fenced block and is only permitted in {LEGACY_FENCE_DOC} (D45).'
            )
        if fences > 1:
            errors.append(f'{md_file}: Fenced blocks {fences}, with a maximum of one (D45) allowed.')
        for line in stripped.split("\n"):
            for term in terms:
                if term in line:
                    errors.append(
                        f'{md_file}: legacy term {term!r} outside the fenced block (D20)'
                    )


def _coverage_table_labels(doc_text):
    """Множество labels решений из таблицы `## Покрытие решений DR-01` документа.
    Заголовок и строка-разделитель markdown-таблицы (`|:--|:--|`) отфильтровываются
    по первой ячейке — она либо буквально `Решение`, либо состоит только из `-`/`:`."""
    idx = doc_text.find(COVERAGE_HEADING)
    if idx == -1:
        return set()
    labels = set()
    for line in doc_text[idx:].split("\n"):
        if not line.startswith("|"):
            continue
        match = COVERAGE_ROW_RE.match(line)
        if not match:
            continue
        first_cell = match.group(1).strip()
        if first_cell == 'Decision' or set(first_cell) <= set("-: "):
            continue
        label_match = COVERAGE_LABEL_RE.match(first_cell)
        if label_match:
            labels.add(label_match.group("label"))
    return labels


def check_coverage_matrix(revision_dir, profile, errors):
    """Сводный гейт покрытия решений (item P3.14, Scope Included в): каждое
    решение `DR-01`, приписанное документу матрицей `COVERAGE_MATRIX_2026_08`,
    обязано иметь СТРОКУ в СОБСТВЕННОЙ таблице покрытия этого документа — не
    «где-то в объединении» (объединение по всей ревизии проверяет, что таблица
    матрицы покрыта целиком, но приписка решения именно СВОЕМУ документу тоже
    часть контракта research/02-…-v1.md §7: решение без правила в своём
    документе — дефект, даже если случайно упомянуто в чужой таблице)."""
    for name, decisions in (
        COVERAGE_MATRIX_2026_09 if revision_dir.name == "v1" else COVERAGE_MATRIX_2026_08
    ).items():
        doc = revision_dir / name
        if not doc.is_file():
            continue
        labels = _coverage_table_labels(doc.read_text(encoding="utf-8"))
        for decision in decisions:
            if decision not in labels:
                errors.append(
                    f"{doc}: The solution described in {decision!r} (research/02-p3-authoring-conventions-v1.md §7) is not covered by any row in table '{COVERAGE_HEADING} DR-01' – the summary coverage gate (P3.14)."
                )


def check_coverage_tables(revision_dir, profile, errors):
    """`research/02-…` §5/§7: каждый документ несёт последним разделом таблицу
    покрытия «решение `DR-01` → маркеры правил». Объединение таблиц по 12 документам
    — машинный гейт item'а P3.14; здесь проверяется НАЛИЧИЕ носителя."""
    for name in profile["required_docs"]:
        doc = revision_dir / name
        if not doc.is_file():
            continue
        if COVERAGE_HEADING not in doc.read_text(encoding="utf-8"):
            errors.append(
                f"{doc}: There is no section '{COVERAGE_HEADING} DR-01' — the solution must be a carrier within the document itself (research/02-… §7)."
            )
