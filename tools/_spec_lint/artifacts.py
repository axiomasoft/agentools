"""Artifact subject, fixture format, golden metadata, Gate B manifest, and executability checks."""

from __future__ import annotations

import hashlib
import json
import re
import sys
import tempfile
from copy import deepcopy
from pathlib import Path

from tools._spec_lint.common import iter_schema_nodes, load_json, report, schema_metrics
from tools._spec_lint.constants import (
    COVERAGE_HEADING,
    FIXTURE_COMMON_REQUIRED,
    FIXTURE_ID_RE,
    FIXTURE_REQUIRED_KEYS,
    FIXTURE_VECTOR_CLASSES,
    LEGACY_FENCE_START,
    LEGACY_TERMS_2026_08,
    MAX_SCHEMA_DEPTH,
    MAX_SCHEMA_SUBSCHEMAS,
    OBSERVATION_KINDS,
    OBSERVATIONAL_ARTIFACT_RULES,
    OBSERVATIONAL_BANNED_KEYS,
    OBSERVATIONAL_BEHAVIOR_RULES,
    OBSERVATIONAL_MAGIC_RE,
    RFC2119_WORDS_RE,
    RULE_LINE_RE_2026_08,
    SCHEMA_MANY_KEYWORDS,
    SCHEMA_MAP_KEYWORDS,
    SCHEMA_ONE_KEYWORDS,
    SCRIPT_STEP_KEYS,
    SESSION_STATES,
)
from tools._spec_lint.schemas import _enumeration_values, _schema_surface, _spec_ref_exists, strip_legacy_fence


def check_fixtures(revision_dir, profile, errors):
    """fixtures — языконезависимые тест-векторы (не часть revision_dir, лежат на
    уровне репозитория). Проверки структурные (без полной JSON-Schema-валидации —
    D14: та приходит с раннером фазы P6); цель — держать векторы и golden-файлы
    честными относительно нормативных доков и формата fixture.json.

    Порог `min_vectors = 0` означает, что корпус ревизии ещё не заведён (его пишет
    фаза P4): отсутствующего каталога в этом случае недостаточно для ошибки."""
    repo_root = revision_dir.resolve().parents[1]
    fixtures_dir = repo_root / profile["fixtures_root"]
    min_vectors = profile["min_vectors"]
    if not fixtures_dir.is_dir():
        if min_vectors == 0:
            return
        errors.append(f"The directory `{profile['fixtures_root']}/` (P0.9) is missing.")
        return

    if profile.get("fixtures_multi_class"):
        # D53/P4.5: три класса проверяются одним структурным проходом; artifact-
        # векторы здесь же исполняются. Traceability добавляется после загрузки
        # rules.json в `check_traceability`, чтобы не заводить второй носитель.
        check_fixtures_format(fixtures_dir, profile, errors)
        return

    fixture_schema_path = fixtures_dir / "schema" / "fixture.json"
    if not fixture_schema_path.is_file():
        errors.append(f"{profile['fixtures_root']}/schema/fixture.json is missing (P0.9)")
    else:
        load_json(fixture_schema_path, errors)

    docs_corpus = "\n".join(
        (revision_dir / name).read_text(encoding="utf-8")
        for name in profile["required_docs"]
        if (revision_dir / name).is_file()
    )

    vectors_dir = fixtures_dir / "vectors"
    vector_files = sorted(vectors_dir.glob("**/*.json")) if vectors_dir.is_dir() else []
    if len(vector_files) < min_vectors:
        errors.append(
            f"{profile['fixtures_root']}/vectors: {len(vector_files)} vectors found, minimum of {min_vectors} (P0.9) is required."
        )

    spec_ref_re = profile["spec_ref_re"]
    seen_ids = {}
    for vf in vector_files:
        data = load_json(vf, errors)
        if data is None:
            continue
        if not isinstance(data, dict):
            errors.append(f'{vf}: The root of the vector must be an object.')
            continue

        for key in FIXTURE_REQUIRED_KEYS:
            if key not in data:
                errors.append(f"{vf}: The required field '{key}' is missing.")
        if any(key not in data for key in FIXTURE_REQUIRED_KEYS):
            continue

        vector_id = data["id"]
        if vf.stem != vector_id:
            errors.append(f"{vf}: The ID of vector '{vector_id}' does not match the filename (Implementation Rules P0.9)")
        if vector_id in seen_ids:
            errors.append(f"{vf}: Duplicate ID '{vector_id}' (already present in {seen_ids[vector_id]})")
        else:
            seen_ids[vector_id] = vf

        spec_refs = data.get("spec_refs")
        if not isinstance(spec_refs, list) or not spec_refs:
            errors.append(f'{vf}: The `spec_refs` list must not be empty (P0.9)')
        else:
            for ref in spec_refs:
                if not isinstance(ref, str) or not spec_ref_re.match(ref):
                    errors.append(f"{vf}: The spec_ref '{ref}' does not conform to the marker format.")
                elif not _spec_ref_exists(ref, docs_corpus):
                    errors.append(f"{vf}: The specification reference '{ref}' was not found in any normative document.")

        if data.get("conformance_level") not in ("L1", "L2", "L3"):
            errors.append(f'{vf}: The conformance level must be L1|L2|L3')

        given = data.get("given")
        if not isinstance(given, dict) or not given.get("tools"):
            errors.append(f'{vf}: `given.tools` must be a non-empty list of descriptors.')

        script = data.get("script")
        if not isinstance(script, list) or not script:
            errors.append(f'{vf}: The script must be a non-empty list of steps.')
        else:
            for i, step in enumerate(script):
                if not isinstance(step, dict) or len(step) != 1:
                    errors.append(f'{vf}: The `script[{i}]` must be an object with exactly one key.')
                    continue
                (step_key,) = step.keys()
                if step_key not in SCRIPT_STEP_KEYS:
                    errors.append(f"{vf}: The `script[{i}]` command uses an unknown key '{step_key}'.")

        expect = data.get("expect")
        if not isinstance(expect, dict):
            errors.append(f'{vf}: `expect` must be an object.')
        else:
            if not isinstance(expect.get("events"), list):
                errors.append(f'{vf}: `expect.events` should be a list.')
            if expect.get("final_state") not in SESSION_STATES:
                errors.append(f'{vf}: The `expect.final_state` is missing or does not correspond to any of the states in the FSM.')

    check_golden_pairs(fixtures_dir / "golden" / "jcs", "vector-*.input.json", errors, min_pairs=3)
    check_golden_pairs(fixtures_dir / "golden" / "idempotency", "key-*.input.json", errors, min_pairs=1)


def check_golden_pairs(golden_dir, input_glob, errors, min_pairs):
    if not golden_dir.is_dir():
        errors.append(f'The directory `{golden_dir}` is missing (P0.9)')
        return
    input_files = sorted(golden_dir.glob(input_glob))
    if len(input_files) < min_pairs:
        errors.append(f'{golden_dir}: {len(input_files)} input files found, a minimum of {min_pairs} is required.')
    for input_file in input_files:
        golden_file = input_file.with_name(input_file.name.replace(".input.json", ".golden.txt"))
        if not golden_file.is_file():
            errors.append(f'{input_file}: No corresponding golden file {golden_file.name}')
            continue
        content = golden_file.read_bytes()
        if not content.endswith(b"\n") or content.endswith(b"\n\n"):
            errors.append(f'{golden_file}: MUST end with exactly one newline character (AU-18)')
        try:
            json.loads(input_file.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f'{input_file}: Invalid JSON ({exc})')


def check_schema_artifact(data, source, errors):
    """Проверки schema-subject, общие для реальных схем и artifact-векторов."""
    if not isinstance(data, (dict, bool)):
        errors.append(f'{source}: The schema should be object|boolean')
        return
    try:
        depth, count = schema_metrics(data)
    except TypeError as exc:
        errors.append(f"{source}: {exc}")
        return
    if depth > MAX_SCHEMA_DEPTH:
        errors.append(f'{source}: schema depth {depth} exceeds maximum {MAX_SCHEMA_DEPTH}')
    if count > MAX_SCHEMA_SUBSCHEMAS:
        errors.append(f'{source}: subschema count {count} exceeds maximum {MAX_SCHEMA_SUBSCHEMAS}')

    inline_enums = {}
    defined_enums = {}
    for path, node in iter_schema_nodes(data):
        if not isinstance(node, dict):
            continue
        ref = node.get("$ref")
        if isinstance(ref, str) and ref.startswith(("http://", "https://")):
            errors.append(
                f'{source}:{path}: network $ref {ref!r} is forbidden (automatic dereferencing, DR-01 §E5, SEP-2106)'
            )
        description = node.get("description")
        if isinstance(description, str):
            found = RFC2119_WORDS_RE.findall(description)
            if found:
                errors.append(
                    f'{source}:{path}: description contains normative keywords {sorted(set(found))}. Requirements belong in Markdown rules (anti-regression #5)'
                )
        values = _enumeration_values(node)
        if values is not None:
            target = defined_enums if "/$defs/" in path else inline_enums
            target.setdefault(values, []).append(path)
    for values, places in sorted(inline_enums.items()):
        if len(places) > 1:
            errors.append(
                f'{source}: enumeration {list(values)} appears inline {len(places)} times and must use one $defs node (anti-regression #1)'
            )
        elif values in defined_enums:
            errors.append(
                f'{source}: The enumeration {list(values)} is declared both in `$defs` and inline, and the inline copy must be a `$ref` (anti-regression #1).'
            )


def check_rule_line_artifact(text, source, errors):
    seen = {}
    for lineno, line in enumerate(text.splitlines(), start=1):
        if not line.strip():
            continue
        match = RULE_LINE_RE_2026_08.match(line)
        if not match:
            errors.append(f'{source}:{lineno}: rule line does not match the grammar')
            continue
        rule_id = match.group("id")
        if rule_id in seen:
            errors.append(f'{source}:{lineno}: duplicate rule identifier {rule_id}')
        else:
            seen[rule_id] = lineno
        reason = match.group("reason")
        if reason is not None and not reason.strip():
            errors.append(f'{source}:{lineno}: silent SKIP is prohibited (DR-01 §J3)')


def check_example_artifact(data, source, errors):
    if not isinstance(data, dict) or not isinstance(data.get("example"), dict) or not isinstance(data.get("schema"), dict):
        errors.append(f'{source}: The `example_block` should contain the `example` and `schema` objects.')
        return
    example = data["example"]
    schema = data["schema"]
    properties, patterns, required = _schema_surface(schema, schema)
    for key in sorted(example):
        if key in properties or any(re.search(pattern, key) for pattern in patterns):
            continue
        errors.append(f'{source}: key {key!r} is not declared (structural check, anti-regression #2)')
    for key in sorted(required - set(example)):
        errors.append(f'{source}: Required field {key!r} is missing (structural validation)')


def check_doc_text_artifact(text, source, errors):
    stripped, fences = strip_legacy_fence(text)
    if fences == -1:
        errors.append(f'{source}: The {LEGACY_FENCE_START} block is not closed.')
        return
    for term in LEGACY_TERMS_2026_08:
        if term in stripped:
            errors.append(f'{source}: legacy term {term!r} outside the fenced block (D20)')


def resolve_artifact_path(repo_root, raw_path, source, errors):
    if not isinstance(raw_path, str) or not raw_path:
        errors.append(f'{source}: The `subject.path` must be a non-empty string.')
        return None
    path = (repo_root / raw_path).resolve()
    try:
        path.relative_to(repo_root.resolve())
    except ValueError:
        errors.append(f'{source}: The `subject.path` points outside the repository root.')
        return None
    if not path.is_file():
        errors.append(f'{source}: subject.path does not exist: {raw_path}')
        return None
    return path


def _artifact_object(raw, source, errors):
    """Разбирает raw subject: проверка получает фактические значения, а не verdict-флаги."""
    try:
        value = json.loads(raw)
    except (TypeError, json.JSONDecodeError) as exc:
        errors.append(f'{source}: Invalid JSON subject ({exc})')
        return None
    if not isinstance(value, dict):
        errors.append(f'{source}: The subject must be a JSON object.')
        return None
    return value


def _actionable_description(value):
    return isinstance(value, str) and re.fullmatch(
        r"Purpose: [^\r\n]+\nCall when: [^\r\n]+\nRequired arguments: [^\r\n]+\nExample: [^\r\n]+",
        value,
    ) is not None


def _closed_authoring_projection(schema):
    """Small deterministic closure oracle for inline authoring-profile candidates."""
    if isinstance(schema, list):
        return [_closed_authoring_projection(value) for value in schema]
    if not isinstance(schema, dict):
        return schema
    result = {key: _closed_authoring_projection(value) for key, value in schema.items()}
    if result.get("type") == "object":
        result["additionalProperties"] = False
    return result


def _walk_schema_nodes(schema):
    if not isinstance(schema, dict):
        return
    yield schema
    for key, value in schema.items():
        if key in SCHEMA_MAP_KEYWORDS and isinstance(value, dict):
            for child in value.values():
                yield from _walk_schema_nodes(child)
        elif key in SCHEMA_ONE_KEYWORDS and isinstance(value, dict):
            yield from _walk_schema_nodes(value)
        elif key in SCHEMA_MANY_KEYWORDS and isinstance(value, list):
            for child in value:
                yield from _walk_schema_nodes(child)


def _lifecycle_transition_reference(repo_root):
    """Parse the canonical ALC-T table; fixture bytes never supply the reference."""
    text = (repo_root / "spec/v1/03_action-lifecycle.md").read_text(encoding="utf-8")
    rows = {}
    pattern = re.compile(r"^\| (ALC-T\d+) \| (.*?) \| `([^`]+)` \| `([^`]+)` \|", re.MULTILINE)
    for transition_id, source, event, target in pattern.findall(text):
        source_value = None if source.startswith("—") else source.strip("`")
        rows[transition_id] = {
            "transition_id": transition_id, "from": source_value, "event": event, "to": target,
        }
    return rows


def validate_artifact_subject(subject, repo_root, source):
    """Возвращает фактические диагностики одного artifact-вектора."""
    errors = []
    kind = subject.get("kind") if isinstance(subject, dict) else None
    if not isinstance(kind, str):
        return [f'{source}: The `subject.kind` attribute is missing.']
    has_path = "path" in subject
    has_inline = "inline" in subject
    if has_path == has_inline:
        return [f'{source}: The subject must choose exactly one of the options: `path` or `inline`.']
    path = resolve_artifact_path(repo_root, subject.get("path"), source, errors) if has_path else None
    inline = subject.get("inline") if has_inline else None
    if has_inline and not isinstance(inline, str):
        errors.append(f'{source}: The `subject.inline` property must be a string.')
        return errors
    if has_path and path is None:
        return errors

    if kind == "schema":
        try:
            data = json.loads(inline if has_inline else path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            return [f'{source}: Invalid JSON ({exc})']
        check_schema_artifact(data, source, errors)
    elif kind == "rule_line":
        check_rule_line_artifact(inline if has_inline else path.read_text(encoding="utf-8"), source, errors)
    elif kind == "example_block":
        try:
            data = json.loads(inline if has_inline else path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            return [f'{source}: Invalid JSON ({exc})']
        check_example_artifact(data, source, errors)
    elif kind == "doc_text":
        check_doc_text_artifact(inline if has_inline else path.read_text(encoding="utf-8"), source, errors)
    elif kind == "derived_schema":
        if has_inline:
            try:
                data = json.loads(inline)
            except json.JSONDecodeError as exc:
                return [f'{source}: Invalid JSON ({exc})']
            if "x_hand_edited_marker" in data:
                errors.append(f'{source}: derived schema differs from generator output (nonempty diff)')
    elif kind == "derived_index":
        try:
            data = json.loads(inline if has_inline else path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            return [f'{source}: Invalid JSON ({exc})']
        if has_inline:
            rules_path = repo_root / "spec/v1/rules.json"
            actual = json.loads(rules_path.read_text(encoding="utf-8"))["rules"]
            expected = next((rule for rule in actual if rule["rule_id"] == data.get("rule_id")), None)
            if expected != data:
                errors.append(f'{source}: rule index differs from generated output (--check)')
        elif not isinstance(data, dict) or not isinstance(data.get("rules"), list):
            errors.append(f'{source}: The `rules.json` file does not contain a list of rules.')
    elif kind == "known_failures":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        rows = data.get("known_failures")
        if not isinstance(rows, list) or not rows or any(
            not isinstance(row, dict)
            or set(row) != {"scenario", "check", "rule_id", "issue"}
            or not all(isinstance(row[key], str) and row[key] for key in row)
            for row in rows
        ):
            errors.append(f'{source}: The baseline entry must include the `scenario/check/rule_id/issue-link`.')
            return errors
        known = {f"{row['scenario']}:{row['check']}" for row in rows}
        if any(row["scenario"].startswith("grease-") or row["check"] == "not_testable" for row in rows):
            errors.append(f'{source}: baseline must not contain GREASE/Not testable')
        runs = data.get("runs")
        if not isinstance(runs, list) or not runs or any(
            not isinstance(run, dict) or set(run) != {"run_id", "implementation", "outcomes"}
            or run.get("implementation") not in {"php", "dart"}
            or not isinstance(run.get("run_id"), str) or not run["run_id"]
            or not isinstance(run.get("outcomes"), dict)
            for run in runs
        ):
            errors.append(f'{source}: The baseline implementation is responsible for handling the raw results of the execution. This includes PHP and Dart.')
        else:
            if any(
                any(run["outcomes"].get(key) != "failed" for run in runs)
                for key in known
            ):
                errors.append(f'{source}: The healed baseline entry must be a result of a failed run.')
    elif kind == "ci_pipeline":
        data = json.loads(inline)
        expected = ["spec_lint", "derived_freshness", "sdk_tests_both", "cross_language_vectors"]
        if data.get("layers") != expected or data.get("order") != "strict" or data.get("missing_subject") != "not_applicable_not_pass":
            errors.append(f'{source}: The four CI layers are incomplete or not in the correct order.')
    elif kind == "harness_boundary":
        data = json.loads(inline)
        required = {"transport": "jsonl-stdio", "stdout": "protocol-only", "stderr": "diagnostics", "adapter_process": "separate"}
        if any(data.get(key) != value for key, value in required.items()):
            errors.append(f'{source}: The harness protocol boundary has been violated.')
    elif kind == "conformance_report":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        records = data.get("vectors")
        if "rule_id" in data:
            if data.get("normative_word") not in {"MUST", "MUST NOT", "SHOULD", "SHOULD NOT", "MAY"} or data.get("outcome") == "Not testable" and (not data.get("reason") or data.get("counts_toward_level") is not False):
                errors.append(f'{source}: Severity/Not testable report violates the contract.')
            return errors
        if not isinstance(records, list) or not records or any(
            not isinstance(row, dict)
            or set(row) != {"id", "level", "outcome", "rule_ids"}
            or not isinstance(row["id"], str) or not row["id"]
            or row["level"] not in {"L1", "L2", "L3"}
            or row["outcome"] not in {"completed", "failed", "not_testable"}
            or not isinstance(row["rule_ids"], list) or not row["rule_ids"]
            for row in records
        ):
            errors.append(f'{source}: The report must include per-vector records with id/outcome/rule_ids.')
            return errors
        if [row["id"] for row in records] != sorted(row["id"] for row in records):
            errors.append(f'{source}: The `per-vector` records are not sorted by `vector_id`.')
        if data.get("submitted_vectors") != [row["id"] for row in records]:
            errors.append(f'{source}: Report lost transmitted vectors')
        failed_l3 = sorted(row["id"] for row in records if row["level"] == "L3" and row["outcome"] != "completed")
        if data.get("failed_l3") != failed_l3:
            errors.append(f'{source}: non-passing L3 vectors are not derived from per-vector outcomes')
        if any(not row.get("reason") for row in data.get("not_testable", [])):
            errors.append(f'{source}: Not testable without a specific reason.')
        if data.get("success") is True and (data.get("failed") or data.get("counts_toward_level") is False):
            errors.append(f'{source}: success contradicts the actual result')
        if "reported_vectors" in data and data.get("submitted_vectors") != data.get("reported_vectors"):
            errors.append(f'{source}: Report lost transmitted vectors')
    elif kind == "extension_identity":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        keys = {"category", "extension_id", "breaking_extension_id", "data_key"}
        if set(data) != keys or data.get("category") != "Unofficial per SEP-2133" or data.get("extension_id") != "dev.agentools/core" or data.get("breaking_extension_id") != "dev.agentools/core-v2" or not re.fullmatch(r"dev\.agentools/[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?", str(data.get("data_key"))) or re.search(r"(?:[-/]v[0-9]+)$", data.get("data_key", "")):
            errors.append(f'{source}: extension identity differs from EXT-1..EXT-9')
    elif kind == "extension_negotiation":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        declaration = data.get("declaration")
        schema_id = data.get("schema_id")
        rev_match = re.search(r"/schema/([^/]+)/", schema_id or "")
        spec_revision = rev_match.group(1) if rev_match else "v1"
        expected_declaration = {
            "map_key": "dev.agentools/core",
            "specRevision": spec_revision,
            "scope": "per_request",
        }
        if (
            set(data) != {"schema_id", "declaration", "absent_peer", "unknown_extension", "cache_scope"}
            or not isinstance(schema_id, str)
            or not schema_id.startswith(f"https://agentools.dev/schema/{spec_revision}/")
            or not isinstance(declaration, dict)
            or declaration != expected_declaration
            or data.get("absent_peer") != "core_or_typed_error"
            or data.get("unknown_extension") != "ignore"
            or data.get("cache_scope") != "exchange"
        ):
            errors.append(f'{source}: extension negotiation differs from EXT-11..EXT-17')
    elif kind == "tool_contract_case":
        data = json.loads(inline)
        required = {"name", "description", "inputSchema", "outputSchema", "annotations", "_meta"}
        annotations = data.get("annotations", {})
        action = data.get("_meta", {}).get("dev.agentools/action", {})
        if set(data) != required:
            errors.append(f'{source}: The descriptor must contain exactly the MCP fields of the profile.')
        if not re.fullmatch(r"[a-z][a-z0-9]*(_[a-z0-9]+)+", str(data.get("name", ""))) or len(data.get("name", "")) > 64:
            errors.append(f'{source}: The name does not match the profile.')
        if set(annotations) != {"readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"}:
            errors.append(f'{source}: Four annotations must be specified explicitly.')
        if not _actionable_description(data.get("description")):
            errors.append(f'{source}: The description does not align with the actionable contract.')
        if action.get("side_effect") != "write" or action.get("confirmation") is not True or annotations.get("readOnlyHint") is not False or annotations.get("destructiveHint") is not False:
            errors.append(f'{source}: The annotations in the `annotations/_meta` directory are not consistent with the `write` profile.')
        if not isinstance(action, dict) or not set(action) <= {"side_effect", "confirmation", "idempotent_commit", "permissions_hint", "content_origin"}:
            errors.append(f'{source}: action block contains a field outside the closed TLP-12 set')
        if data.get("outputSchema", {}).get("type") != "object":
            errors.append(f'{source}: The `outputSchema` must define the `structuredContent`.')
    elif kind == "tool_catalog":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        tools = data.get("tools")
        if not isinstance(tools, list) or not tools or any(not isinstance(row, dict) for row in tools):
            errors.append(f'{source}: The tool catalog is responsible for providing raw descriptors.')
        else:
            names = [row.get("name") for row in tools]
            if any(not isinstance(name, str) or not name for name in names) or len(names) != len(set(names)):
                errors.append(f'{source}: tool names in the catalog are not unique')
    elif kind == "descriptor_digest_case":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        descriptor, digest_input = data.get("descriptor"), data.get("digest_input")
        keys = ["name", "description", "inputSchema", "outputSchema", "annotations"]
        if not isinstance(descriptor, dict) or not isinstance(digest_input, dict) or set(digest_input) != set(keys) or any(digest_input.get(key) != descriptor.get(key) for key in keys):
            errors.append(f'{source}: descriptor_digest input must contain exactly five members')
        if data.get("algorithm") != ["jcs", "utf8", "sha256"]:
            errors.append(f'{source}: The `descriptor_digest` is calculated as JCS → UTF-8 → SHA-256')
        if any(key in digest_input for key in ("_meta", "title", "icons")):
            errors.append(f'{source}: The `descriptor_digest` input contains non-normalized fields.')
        if data.get("capture_phase") != "prepare":
            errors.append(f'{source}: The digest is non-deterministic or calculated on `prepare`.')
        if data.get("mismatch_code") != "agentools.precondition.descriptor_drift":
            errors.append(f'{source}: descriptor_drift replaced by a general error')
    elif kind == "authoring_schema_profile":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        published, authoring = data.get("published"), data.get("authoring")
        if set(data) != {"published", "authoring"} or not isinstance(published, dict) or not isinstance(authoring, dict):
            errors.append(f'{source}: The authoring schema profile differs from TLP-26 to TLP-32.')
            return errors
        published_nodes = list(_walk_schema_nodes(published))
        if any(node.get("additionalProperties") is False or "unevaluatedProperties" in node for node in published_nodes):
            errors.append(f'{source}: published schema is closed (TLP-26)')
        if authoring != _closed_authoring_projection(published):
            errors.append(f'{source}: authoring schema is not a generator-derived closure (TLP-27)')
        if any("enum" in node for node in published_nodes):
            errors.append(f'{source}: extensible values use a bare enum instead of oneOf+const+pattern (TLP-28)')
        if any(
            isinstance(node.get("patternProperties"), dict)
            and any(pattern != "^dev\\.[a-z0-9.-]+/[A-Za-z0-9._-]+$" for pattern in node["patternProperties"])
            for node in published_nodes
        ):
            errors.append(f'{source}: patternProperties applied to known keys (TLP-30)')
        if any("prefixItems" in node or isinstance(node.get("items"), list) for node in published_nodes):
            errors.append(f'{source}: tuple must be an object with named fields (TLP-31)')
        if re.search(r"(?<![A-Za-z0-9_.-])-?\d+(?:\.\d+)?[eE][+-]?\d+", inline):
            errors.append(f'{source}: exact quantity uses exponent notation (TLP-32)')
    elif kind == "lifecycle_index":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        reference = _lifecycle_transition_reference(repo_root)
        if set(data) != {"transition_id", "from", "event", "to"} or reference.get(data.get("transition_id")) != data:
            errors.append(f'{source}: the new state/event is out of sync with the ALC-14 matrix')
    elif kind == "rule_deviation_note":
        text = inline if has_inline else path.read_text(encoding="utf-8")
        if not re.search('level L[123], because .+', text):
            errors.append(f'{source}: missing OVR-14 level justification')
    elif kind == "grease_registration":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        vectors = data.get("vectors")
        kinds = {row.get("kind") for row in vectors} if isinstance(vectors, list) and all(isinstance(row, dict) for row in vectors) else set()
        if kinds != {"unknown_event", "unknown_error_category", "unknown_extension_key"} or any(not isinstance(row.get("id"), str) or not row["id"] or not isinstance(row.get("value"), str) or not row["value"] for row in vectors):
            errors.append(f'{source}: GREASE registration must contain three unknown values')
        vector_ids = {row.get("id") for row in vectors} if isinstance(vectors, list) else set()
        runs = data.get("runs")
        if not isinstance(runs, list) or {run.get("implementation") for run in runs if isinstance(run, dict)} != {"php", "dart"} or any(
            not isinstance(run, dict) or set(run) != {"run_id", "implementation", "executed_vectors"}
            or not isinstance(run.get("run_id"), str) or not run["run_id"]
            or set(run.get("executed_vectors", [])) != vector_ids
            for run in runs or []
        ):
            errors.append(f'{source}: GREASE must execute in each raw PHP/Dart run')
    elif kind == "tool_result_case":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        schema, result = data.get("outputSchema"), data.get("result")
        required = schema.get("required", []) if isinstance(schema, dict) else []
        if not isinstance(result, dict) or not isinstance(required, list) or any(key not in result for key in required):
            errors.append(f'{source}: The structured result does not conform to the output schema.')
    elif kind == "tool_description":
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        if set(data) != {"description"} or not _actionable_description(data.get("description")):
            errors.append(f'{source}: The description does not align with the actionable contract.')
    elif kind in {"security_authoring", "audit_schema"}:
        data = _artifact_object(inline, source, errors)
        if data is None:
            return errors
        raw = json.dumps(data, ensure_ascii=False)
        forbidden = "delegation_claim" if kind == "security_authoring" else "gen_ai.provider.name"
        if forbidden in raw:
            errors.append(f'{source}: {kind} contains an unauthorized external/claim carrier {forbidden}')
    elif kind in {"traceability_index", "fixture_vector", "tool_descriptor"}:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            return [f'{source}: Invalid JSON ({exc})']
        if kind == "traceability_index" and not isinstance(data.get("rules"), list):
            errors.append(f'{source}: The traceability index does not enforce any rules.')
        elif kind == "fixture_vector" and not all(key in data for key in FIXTURE_COMMON_REQUIRED):
            errors.append(f'{source}: The `fixture_vector` does not conform to the standard format.')
        elif kind == "tool_descriptor" and not all(key in data for key in ("name", "description", "inputSchema", "_meta")):
            errors.append(f'{source}: The tool descriptor is incomplete.')
    elif kind == "coverage_table":
        if COVERAGE_HEADING not in path.read_text(encoding="utf-8"):
            errors.append(f'{source}: The solution coverage table is missing.')
    elif kind in {
        "codegen_boundary", "revision_conventions", "rule_deviation_note", "mcp_pin",
        "revision_status", "harness_boundary", "conformance_report",
    }:
        # Для path-носителей существование уже проверено; их полная семантика входит
        # в общий проход ревизии. Inline-носители этих закрытых форм проверены выше.
        pass
    else:
        errors.append(f'{source}: unknown kind artifact vector {kind!r}')
    return errors


def check_artifact_expectation(vf, data, fixtures_root, errors):
    subject = data.get("subject")
    expect = data.get("expect")
    if not isinstance(subject, dict) or not isinstance(expect, dict):
        return
    repo_root = fixtures_root.resolve().parents[1]
    actual = validate_artifact_subject(subject, repo_root, vf)
    verdict = expect.get("linter")
    if verdict == "accept" and actual:
        errors.append(f"{vf}: Expected `accept`, but actually received `reject`: {' | '.join(actual)}")
    elif verdict == "reject" and not actual:
        errors.append(f'{vf}: Expected rejection, but actually accepted.')
    elif verdict == "reject":
        needle = expect.get("diagnostic_substring")
        if not isinstance(needle, str) or not needle:
            errors.append(f'{vf}: The obligation to provide the `diagnostic_substring` must be fulfilled.')
        elif needle not in "\n".join(actual):
            errors.append(
                f"{vf}: expected diagnostic substring {needle!r} in: {' | '.join(actual)}"
            )


def check_fixtures_format(fixtures_root, profile, errors):
    """`--fixtures-check` (P4.1, Scope Included е): структурная сверка КАЖДОГО файла
    корпуса `fixtures/v1/**` со схемой своего класса — не полная JSON-Schema-
    валидация (D14, stdlib-only: та приходит эмпирически и с раннером
    фазы P6), а проверка обязательных полей, потолка `spec_rule_ids` и соответствия
    каталога классу. `spec_ref_re` берётся из профиля ревизии (`resolve_profile`) —
    маркер вектора и маркер правила ревизии проверяются ОДНОЙ грамматикой, а не
    второй копией (anti-regression №3 наоборот)."""
    schema_dir = fixtures_root / "schema"
    spec_ref_re = profile["spec_ref_re"]
    seen_ids = {}
    vector_count = 0
    for dirname, meta in FIXTURE_VECTOR_CLASSES.items():
        schema_path = schema_dir / meta["schema"]
        if not schema_path.is_file():
            errors.append(f"{schema_path} is missing – the class schema for {meta['class']!r} (P4.1)")
            continue
        load_json(schema_path, errors)

        directory = fixtures_root / dirname
        if not directory.is_dir():
            continue
        pattern = "**/*.json" if dirname == "vectors" else "*.json"
        files = sorted(directory.glob(pattern))
        vector_count += len(files)

        for vf in files:
            data = load_json(vf, errors)
            if data is None:
                continue
            if not isinstance(data, dict):
                errors.append(f'{vf}: The root of the vector must be an object.')
                continue

            missing = [k for k in FIXTURE_COMMON_REQUIRED if k not in data]
            if missing:
                errors.append(f'{vf}: Missing required fields {missing}')
                continue

            vector_id = data["id"]
            if not isinstance(vector_id, str) or not FIXTURE_ID_RE.match(vector_id):
                errors.append(f'{vf}: The ID `{vector_id!r}` does not conform to the format `<area>-<NNN>` (README.md §8).')
            elif vf.stem != vector_id:
                errors.append(f'{vf}: The vector ID `{vector_id!r}` does not match the filename.')

            key = (dirname, vector_id)
            if key in seen_ids:
                errors.append(f'{vf}: Duplicate ID {vector_id!r} in catalog {dirname!r} (already present in {seen_ids[key]})')
            else:
                seen_ids[key] = vf

            if data["vector_class"] != meta["class"]:
                errors.append(
                    f"{vf}: The `vector_class` for {data['vector_class']!r} does not match the catalog class {dirname!r} (expected {meta['class']!r})."
                )
            if data["spec_rev"] != fixtures_root.name:
                errors.append(
                    f"{vf}: The specification revision {data['spec_rev']!r} must be {fixtures_root.name!r}"
                )

            rule_ids = data["spec_rule_ids"]
            if not isinstance(rule_ids, list) or not rule_ids:
                errors.append(f'{vf}: The `spec_rule_ids` list must not be empty.')
            else:
                if len(rule_ids) > 8:
                    errors.append(
                        f'{vf}: `spec_rule_ids` carries {len(rule_ids)} markers, with a maximum of 8 (anti-decay, research/03-… §7)'
                    )
                for ref in rule_ids:
                    if not isinstance(ref, str) or not spec_ref_re.match(ref):
                        errors.append(f'{vf}: The `spec_rule_id {ref!r}` does not conform to the revision marker v1 format.')

            if data["conformance_level"] not in ("L1", "L2", "L3"):
                errors.append(f'{vf}: The conformance level must be L1|L2|L3')

            required_extra = meta["required"]
            missing_extra = [k for k in required_extra if k not in data]
            if missing_extra:
                errors.append(f"{vf}: Missing required fields for class {meta['class']!r}: {missing_extra}")

            allowed_keys = set(FIXTURE_COMMON_REQUIRED) | set(required_extra)
            if dirname == "harness":
                allowed_keys.add("mcp_errors")
            unknown = sorted(set(data) - allowed_keys)
            if unknown:
                errors.append(f"{vf}: Unknown top-level fields in {unknown} (class schema {meta['class']!r} is closed)")

            if dirname == "vectors":
                given = data.get("given")
                script = data.get("script")
                expect = data.get("expect")
                if not isinstance(given, dict) or not isinstance(given.get("tools"), list) or not given["tools"]:
                    errors.append(f'{vf}: `given.tools` must be a non-empty list.')
                if not isinstance(script, list) or not script:
                    errors.append(f'{vf}: The script must be a non-empty list.')
                if not isinstance(expect, dict) or not isinstance(expect.get("events"), list):
                    errors.append(f'{vf}: `expect.events` should be a list.')
            elif dirname == "static":
                subject = data.get("subject")
                expect = data.get("expect")
                if not isinstance(subject, dict) or (("path" in subject) == ("inline" in subject)):
                    errors.append(f'{vf}: The subject must choose exactly one of the options: `path` or `inline`.')
                if not isinstance(expect, dict) or expect.get("linter") not in ("accept", "reject"):
                    errors.append(f'{vf}: expect.linter should be accept|reject')
                elif expect["linter"] == "reject" and not expect.get("diagnostic_substring"):
                    errors.append(f'{vf}: The obligation to provide the `diagnostic_substring` must be fulfilled.')
                check_artifact_expectation(vf, data, fixtures_root, errors)
            elif dirname == "harness":
                transcript = data.get("transcript")
                expect = data.get("expect")
                if not isinstance(transcript, list) or not transcript:
                    errors.append(f'{vf}: The transcript must be a non-empty list.')
                else:
                    for index, row in enumerate(transcript):
                        if not isinstance(row, dict) or set(row) != {"direction", "message"}:
                            errors.append(f'{vf}: The `transcript[{index}]` must only carry the direction/message.')
                        elif row.get("direction") not in ("runner_to_adapter", "adapter_to_runner"):
                            errors.append(f'{vf}: transcript[{index}].direction is unknown')
                if not isinstance(expect, dict) or expect.get("outcome") not in ("conformant", "violation"):
                    errors.append(f'{vf}: The `expect.outcome` must conform / violate')
                elif expect["outcome"] == "violation" and not expect.get("violated_rule"):
                    errors.append(f'{vf}: The party in violation is obligated to bear the consequences of the violated rule.')
                has_cfh55 = "CFH-55" in rule_ids if isinstance(rule_ids, list) else False
                mcp_errors = data.get("mcp_errors")
                if has_cfh55:
                    expected_names = {
                        "MissingRequiredClientCapabilityError",
                        "UnsupportedProtocolVersionError",
                    }
                    if not isinstance(mcp_errors, list) or len(mcp_errors) != 2 or {
                        row.get("name") for row in mcp_errors if isinstance(row, dict)
                    } != expected_names or any(
                        not isinstance(row, dict) or set(row) != {"name", "code"} or not isinstance(row.get("code"), int)
                        for row in mcp_errors
                    ):
                        errors.append(f'{vf}: CFH-55 must contain exactly two `mcp_errors` entries, each with a unique name/code.')
                    elif vector_id == "hmcpcode-001" and {
                        row["name"]: row["code"] for row in mcp_errors
                    } != {"MissingRequiredClientCapabilityError": -32003, "UnsupportedProtocolVersionError": -32004}:
                        errors.append(f'{vf}: CFH-55 must be responsible for the core codes -32003/-32004.')
                elif mcp_errors is not None:
                    errors.append(f'{vf}: The `mcp_errors` setting is only valid for the CFH-55 harness case.')

    positive = fixtures_root / "harness" / "hmcpcode-001.json"
    negative = fixtures_root / "harness" / "hmcpcodebad-001.json"
    if positive.exists() or negative.exists():
        positive_data, negative_data = load_json(positive, errors), load_json(negative, errors)
        if not isinstance(positive_data, dict) or not isinstance(negative_data, dict):
            errors.append('The CFH-55 harness specification must consist of two JSON objects.')
        else:
            def _pair_view(data):
                return {key: value for key, value in data.items() if key not in {"id", "title", "expect", "mcp_errors"}}
            if _pair_view(positive_data) != _pair_view(negative_data):
                errors.append('The CFH-55 negative test must preserve both the transcript and the positive pair.')
            pos = {row.get("name"): row.get("code") for row in positive_data.get("mcp_errors", []) if isinstance(row, dict)}
            neg = {row.get("name"): row.get("code") for row in negative_data.get("mcp_errors", []) if isinstance(row, dict)}
            changed = [name for name in pos if pos.get(name) != neg.get(name)]
            if len(changed) != 1 or set(pos) != set(neg) or negative_data.get("expect") != {"outcome": "violation", "violated_rule": "CFH-55"}:
                errors.append('CFH-55 negative must change exactly one code and wait for a violation/CFH-55 to occur.')

    check_golden_meta(fixtures_root, profile, errors)
    if vector_count < profile["min_vectors"]:
        errors.append(
            f"{fixtures_root}: {vector_count} vectors belonging to three classes were found. A minimum of {profile['min_vectors']} is required."
        )


def check_golden_meta(fixtures_root, profile, errors):
    """Golden-кейсы (`README.md` §7) не несут `spec_rule_ids` в самом `.input.json`/
    `.golden.txt`: это исказило бы официальный тест-вектор RFC 8785/пару ключа
    идемпотентности. Успешный кейс имеет `.golden.txt`; отрицательный — ровно один
    `.error.json` с кодом ошибки и получает сырой JSON с дублирующимися ключами.
    Покрытие регистрирует компаньон `<имя>.meta.json`: ровно один на кейс, ровно два
    поля (`spec_rule_ids`, `conformance_level`), без полей вектора (`id`/
    `vector_class`/`spec_rev` — компаньон не вектор ни одного из трёх классов)."""
    golden_dir = fixtures_root / "golden"
    if not golden_dir.is_dir():
        return
    spec_ref_re = profile["spec_ref_re"]
    for pair_file in sorted(golden_dir.glob("**/*.input.json")):
        stem = pair_file.name[: -len(".input.json")]
        golden_txt = pair_file.with_name(f"{stem}.golden.txt")
        error_json = pair_file.with_name(f"{stem}.error.json")
        meta_path = pair_file.with_name(f"{stem}.meta.json")
        outcomes = [path for path in (golden_txt, error_json) if path.is_file()]
        if not outcomes:
            errors.append(f'{pair_file}: No result from {golden_txt.name} or {error_json.name}')
        elif len(outcomes) > 1:
            errors.append(f'{pair_file}: {golden_txt.name} and {error_json.name} both exist simultaneously.')
        elif error_json.is_file():
            error_data = load_json(error_json, errors)
            if isinstance(error_data, dict):
                if set(error_data) != {"code"}:
                    errors.append(f'{error_json}: A negative golden case only contains the `code` field.')
                elif error_data["code"] != "agentools.validation.canonicalization_failed":
                    errors.append(f"{error_json}: The code must be 'agentools.validation.canonicalization_failed'")
            try:
                duplicate_keys = []

                def collect_pairs(pairs, found=duplicate_keys):
                    seen = set()
                    found.extend(key for key, _ in pairs if key in seen or seen.add(key))
                    return dict(pairs)

                json.loads(pair_file.read_text(encoding="utf-8"), object_pairs_hook=collect_pairs)
                if not duplicate_keys:
                    errors.append(f'{pair_file}: The negative golden case should carry a duplicate object key.')
            except json.JSONDecodeError as exc:
                errors.append(f'{pair_file}: Invalid raw JSON ({exc})')
        if not meta_path.is_file():
            errors.append(f'{pair_file}: missing companion {meta_path.name} (uncovered golden pair, README.md §7)')
            continue
        meta = load_json(meta_path, errors)
        if not isinstance(meta, dict):
            continue
        unknown = sorted(set(meta) - {"spec_rule_ids", "conformance_level"})
        if unknown:
            errors.append(f'{meta_path}: Unknown fields {unknown} (the companion carries only `spec_rule_ids`/`conformance_level`)')
        rule_ids = meta.get("spec_rule_ids")
        if not isinstance(rule_ids, list) or not rule_ids:
            errors.append(f'{meta_path}: The `spec_rule_ids` list must not be empty.')
        else:
            for ref in rule_ids:
                if not isinstance(ref, str) or not spec_ref_re.match(ref):
                    errors.append(f'{meta_path}: The `spec_rule_id {ref!r}` does not conform to the revision marker format {fixtures_root.name}.')
        if meta.get("conformance_level") not in ("L1", "L2", "L3"):
            errors.append(f'{meta_path}: The conformance level must be L1|L2|L3')

    for meta_path in sorted(golden_dir.glob("**/*.meta.json")):
        stem = meta_path.name[: -len(".meta.json")]
        if not meta_path.with_name(f"{stem}.input.json").is_file():
            errors.append(f'{meta_path}: no corresponding {stem}.input.json (unpaired companion)')

    for error_path in sorted(golden_dir.glob("**/*.error.json")):
        stem = error_path.name[: -len(".error.json")]
        if not error_path.with_name(f"{stem}.input.json").is_file():
            errors.append(f'{error_path}: No corresponding {stem}.input.json (result without input)')


def collect_coverage_records(fixtures_root, errors):
    """Все носители `spec_rule_ids`: три класса векторов + golden-meta."""
    records = []
    patterns = (
        ("behavior", fixtures_root / "vectors", "**/*.json"),
        ("artifact", fixtures_root / "static", "*.json"),
        ("harness", fixtures_root / "harness", "*.json"),
        ("golden", fixtures_root / "golden", "**/*.meta.json"),
    )
    for vector_class, root, pattern in patterns:
        if not root.is_dir():
            continue
        for path in sorted(root.glob(pattern)):
            data = load_json(path, errors)
            if not isinstance(data, dict):
                continue
            record_id = data.get("id") if vector_class != "golden" else path.name[:-len(".meta.json")]
            records.append({"class": vector_class, "id": record_id, "path": path, "data": data})
    return records


GATE_B_MANIFEST_VERSION = 1


GATE_B_REPORTED_CARRIER_COUNT = 32


GATE_B_CARRIERS = (
    "audit-004", "cfhbaseline-001", "cfhgrease-001", "cfhreport-001",
    "clarificationstate-001", "confdual-001", "confpolicy-001", "conftoken-001",
    "extidentity-001", "extnegotiation-001", "lifecycleconcurrency-001",
    "lifecyclefold-001", "lifecycleindex-001", "lifecycleintegrity-001", "longop-002",
    "ovrdev-001", "profileuntrusted-001", "scenario-004", "scnnocode-003",
    "scnorder-002", "security-001", "security-002", "security-003", "security-004",
    "toolauthoring-001", "toolcontract-001", "tooldigest-001",
)


_MISSING = object()


def _json_pointer_get(value, pointer):
    """Возвращает наблюдаемое значение либо sentinel, не стирая absence в `null`."""
    if pointer == "":
        return value
    if not isinstance(pointer, str) or not pointer.startswith("/"):
        return _MISSING
    current = value
    for token in pointer[1:].split("/"):
        token = token.replace("~1", "/").replace("~0", "~")
        if isinstance(current, dict) and token in current:
            current = current[token]
        elif isinstance(current, list) and token.isdigit() and int(token) < len(current):
            current = current[int(token)]
        else:
            return _MISSING
    return current


def _pointer_child(path, token):
    return f"{path}/{str(token).replace('~', '~0').replace('/', '~1')}"


def _input_counterfactuals(left, right, path=""):
    """Находит input-only различия, сворачивая list-tail в длину контейнера.

    `given` и `script` — единственный допустимый stimulus. Отсутствующий leaf и
    разная длина списка не маскируются выдуманным индексом: это отдельные relation.
    """
    if type(left) is not type(right):
        return [{"pointer": path, "relation": "value", "left": left, "right": right}]
    if isinstance(left, dict):
        differences = []
        for key in sorted(set(left) | set(right)):
            child = _pointer_child(path, key)
            if key not in left or key not in right:
                differences.append({
                    "pointer": child,
                    "relation": "presence",
                    "left": left.get(key, _MISSING),
                    "right": right.get(key, _MISSING),
                })
            else:
                differences.extend(_input_counterfactuals(left[key], right[key], child))
        return differences
    if isinstance(left, list):
        differences = []
        for index, (left_item, right_item) in enumerate(zip(left, right)):
            differences.extend(_input_counterfactuals(left_item, right_item, _pointer_child(path, index)))
        if len(left) != len(right):
            differences.append({"pointer": path, "relation": "length", "left": len(left), "right": len(right)})
        return differences
    return [] if left == right else [{"pointer": path, "relation": "value", "left": left, "right": right}]


def _expectation_oracle(data):
    expect = data.get("expect") if isinstance(data.get("expect"), dict) else {}
    events = expect.get("events") if isinstance(expect.get("events"), list) else []
    return {
        "final_state": expect.get("final_state"),
        "event_kinds": [event.get("kind") for event in events if isinstance(event, dict)],
    }


def _explicit_stimulus_pointers(data):
    expect = data.get("expect") if isinstance(data.get("expect"), dict) else {}
    events = expect.get("events") if isinstance(expect.get("events"), list) else []
    pointers = []
    for event in events:
        payload = event.get("payload") if isinstance(event, dict) else None
        pointer = payload.get("stimulus_pointer") if isinstance(payload, dict) else None
        if isinstance(pointer, str):
            pointers.append(pointer)
    return sorted(set(pointers))


def _pair_evidence(rule_id, records, errors):
    """Строит единственное typed evidence-отношение для behavior rule-pair."""
    members = sorted(records, key=lambda record: record["id"])
    if len(members) != 2 or any(record["class"] != "behavior" for record in members):
        errors.append(f'gate-b remediation: {rule_id} requires exactly 2 behavior members')
        return None
    left, right = members
    left_input = {key: left["data"].get(key) for key in ("given", "script")}
    right_input = {key: right["data"].get(key) for key in ("given", "script")}
    differences = _input_counterfactuals(left_input, right_input)
    if len(differences) != 1:
        errors.append(
            f"gate-b remediation: {rule_id} {left['id']}/{right['id']} must have exactly one given/script counterfactual, with {len(differences)} obtained."
        )
        return None
    difference = differences[0]
    pointer = difference["pointer"]
    relation = difference["relation"]
    explicit = _explicit_stimulus_pointers(left["data"]) + _explicit_stimulus_pointers(right["data"])
    if explicit and any(candidate != pointer for candidate in explicit):
        errors.append(
            f'gate-b remediation: {rule_id} explicit stimulus_pointer {sorted(set(explicit))} does not match {pointer}'
        )
        return None

    observations = []
    for record in members:
        value = _json_pointer_get({"given": record["data"].get("given"), "script": record["data"].get("script")}, pointer)
        observation = {"id": record["id"], "oracle": _expectation_oracle(record["data"])}
        if relation == "presence":
            observation["present"] = value is not _MISSING
            if value is not _MISSING:
                observation["value_hash"] = hashlib.sha256(_canonical_json(value).encode("utf-8")).hexdigest()
        elif relation == "length":
            if not isinstance(value, list):
                errors.append(f"gate-b remediation: {rule_id} {record['id']} length pointer {pointer} does not point to the main `list-container`.")
                return None
            observation["length"] = len(value)
        else:
            if value is _MISSING:
                errors.append(f"gate-b remediation: {rule_id} {record['id']} value pointer {pointer} is missing")
                return None
            observation["value_hash"] = hashlib.sha256(_canonical_json(value).encode("utf-8")).hexdigest()
        observations.append(observation)

    if relation == "presence" and {item["present"] for item in observations} != {False, True}:
        errors.append(f'gate-b remediation: The `{rule_id}` presence relation does not distinguish between "absent" and "present".')
        return None
    if relation == "length" and observations[0]["length"] == observations[1]["length"]:
        errors.append(f'gate-b remediation: The `{rule_id}` length relation does not differentiate between lengths.')
        return None
    if relation == "value" and observations[0]["value_hash"] == observations[1]["value_hash"]:
        errors.append(f'gate-b remediation: The `{rule_id}` value relation does not distinguish between canonical values.')
        return None
    return {"pointer": pointer, "relation": relation, "members": observations}


def _canonical_json(value):
    return json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def _validate_gate_b_manifest(actual, expected):
    """Pure validator: фактический manifest обязан быть exact projection corpus+matrix."""
    if not isinstance(actual, dict):
        return ['gate-b remediation: the manifest must be a JSON object']
    if _canonical_json(actual) != _canonical_json(expected):
        return ['gate-b remediation: The manifest is not an exact, deterministic projection corpus + matrix.']
    return []


GATE_B_SEMANTIC_MANIFEST_VERSION = 2


def _observational_finding(rule_id):
    if rule_id in {"TLP-11", "TLP-25"}:
        return "F9"
    if rule_id in {"TLP-7", "TLP-12", "TLP-26", "TLP-27", "TLP-28", "TLP-30", "TLP-31", "TLP-32", "ALC-14"}:
        return "F10"
    if rule_id.startswith("ALC-"):
        return "F11"
    if rule_id.startswith("CNF-") or rule_id.startswith("CLR-"):
        return "F12"
    if rule_id.startswith("AOB-"):
        return "F13"
    if rule_id.startswith("SEC-"):
        return "F14"
    return "F15"


def _spec_source_digest(repo_root):
    root = repo_root / "spec/v1"
    digest = hashlib.sha256()
    # The revision lock includes this manifest's hash and is generated after it.
    for path in sorted(p for p in root.rglob("*") if p.is_file() and p != root / "revision.lock.json"):
        digest.update(path.relative_to(repo_root).as_posix().encode("utf-8"))
        digest.update(b"\0")
        digest.update(path.read_bytes())
        digest.update(b"\0")
    return digest.hexdigest()


def _semantic_preflight_checks(by_rule, repo_root):
    """P4.20: named sufficiency checks plus one schema-valid/raw mutant per gap class."""
    errors = []
    results = []

    def bundle(*rule_ids):
        return {
            rule_id: [deepcopy(record["data"]) for record in sorted(by_rule.get(rule_id, []), key=lambda row: row["id"])[:2]]
            for rule_id in rule_ids
        }

    def observations(data, kind):
        return [row for row in data.get("expect", {}).get("observations", []) if row.get("kind") == kind]

    def tool_call(data):
        return next(step["llm_stub"]["toolCall"] for step in data["script"] if "llm_stub" in step)

    def register(name, rule_ids, predicate, mutate):
        source = bundle(*rule_ids)
        canonical = False
        mutant_rejected = False
        try:
            canonical = bool(predicate(source))
        except (KeyError, IndexError, TypeError, ValueError, StopIteration, json.JSONDecodeError):
            canonical = False
        try:
            mutant = deepcopy(source)
            mutate(mutant)
            mutant_rejected = not bool(predicate(mutant))
        except (KeyError, IndexError, TypeError, ValueError, StopIteration, json.JSONDecodeError):
            mutant_rejected = True
        if not canonical:
            errors.append(f'semantic preflight {name}: canonical carrier does not prove the invariant')
        if canonical and not mutant_rejected:
            errors.append(f'semantic preflight {name}: address mutation not rejected')
        results.append({
            "name": name,
            "rule_ids": list(rule_ids),
            "result": "passed" if canonical and mutant_rejected else "failed",
            "mutant": "rejected" if mutant_rejected else "accepted",
        })

    confirmation_keys = ("proposal_count", "token_issue_count", "token_consume_count", "decision_event_count")

    def confirmation_layer(source):
        for rule_id in ("TLP-11", "CNF-6", "CNF-8"):
            left, right = source[rule_id]
            left_obs = observations(left, "confirmation_boundary")
            right_obs = observations(right, "confirmation_boundary")
            if len(left_obs) != 1 or left_obs != right_obs or any(left_obs[0].get(key) != 1 for key in confirmation_keys):
                return False
            if any(observations(data, "tool_boundary")[0].get("calls") != 1 for data in (left, right)):
                return False
        tlp_left, tlp_right = source["TLP-11"]
        actions = [data["given"]["tools"][0]["_meta"]["dev.agentools/action"] for data in (tlp_left, tlp_right)]
        cnf6 = [data["given"]["policy"]["rules"][0] for data in source["CNF-6"]]
        cnf8 = [data["given"]["policy"]["rules"][0] for data in source["CNF-8"]]
        return (
            {row["side_effect"] for row in actions} == {"write"}
            and {row["confirmation"] for row in actions} == {"none", "confirm"}
            and {row["verdict"] for row in cnf6} == {"allow", "ask"}
            and all(data["given"]["tools"][0]["_meta"]["dev.agentools/action"]["side_effect"] == "irreversible" for data in source["CNF-6"])
            and len({row["scope"] for row in cnf8}) == 2
            and {row["verdict"] for row in cnf8} == {"ask"}
        )

    def mutate_confirmation(source):
        observations(source["TLP-11"][0], "confirmation_boundary")[0]["token_consume_count"] = 0

    register("confirmation-layer-boundary", ("TLP-11", "CNF-6", "CNF-8"), confirmation_layer, mutate_confirmation)

    allowed_operations = {"GetPromptRequest", "ReadResourceRequest", "CallToolRequest", "GetTaskPayloadRequest"}

    def clarification_operations(source):
        rows = source["CLR-8"]
        operations = [observations(data, "task_binding")[0]["input_required_operations"] for data in rows]
        raw_operations = [next(step["task_message"]["operation"] for step in data["script"] if "task_message" in step) for data in rows]
        states = [observations(data, "task_binding")[0]["state"] for data in rows]
        final_states = [data["expect"]["final_state"] for data in rows]
        return (
            all(set(items) <= allowed_operations for items in operations)
            and raw_operations == ["ListResourcesRequest", "GetTaskPayloadRequest"]
            and operations == [[], ["GetTaskPayloadRequest"]]
            and states == ["failed", "input_required"]
            and final_states == ["failed", "running"]
        )

    register(
        "clarification-protocol-operations", ("CLR-8",), clarification_operations,
        lambda source: next(step["task_message"] for step in source["CLR-8"][0]["script"] if "task_message" in step).update(operation="GetTaskPayloadRequest"),
    )

    def mapping_registry(source):
        rows = source["AOB-25"]
        registered = [row["given"]["driver_state"]["audit_export"]["registered_mappings"] for row in rows]
        selected = [row["given"]["driver_state"]["audit_export"]["mapping_version"] for row in rows]
        membership = [value in {entry["version"] for entry in registry} for value, registry in zip(selected, registered)]
        counts = [observations(row, "audit_sink")[0]["record_count"] for row in rows]
        return registered[0] == registered[1] and membership == [False, True] and counts == [0, 1]

    register(
        "audit-independent-mapping-registry", ("AOB-25",), mapping_registry,
        lambda source: source["AOB-25"][1]["given"]["driver_state"]["audit_export"].pop("registered_mappings"),
    )

    def wire_bytes(entries):
        return len(",".join(f"{entry['key']}={entry['value']}" for entry in entries).encode("utf-8"))

    def baggage_wire_limit(source):
        rows = source["AOB-31"]
        measures = [(len(row["given"]["driver_state"]["baggage"]), wire_bytes(row["given"]["driver_state"]["baggage"])) for row in rows]
        sinks = [observations(row, "audit_sink")[0] for row in rows]
        return (
            measures == [(65, 8195), (64, 8192)]
            and sinks[0]["record_count"] == 0 and sinks[0]["attribute_names"] == []
            and sinks[1]["record_count"] == 1 and sinks[1]["baggage_bytes"] == 8192
        )

    register(
        "baggage-wire-byte-boundary", ("AOB-31",), baggage_wire_limit,
        lambda source: observations(source["AOB-31"][1], "audit_sink")[0].update(baggage_bytes=8191),
    )

    def derivation_lineage(source):
        rows = source["SEC-9"]
        origins = []
        for row in rows:
            provenance = row["given"]["driver_state"]["provenance"][0]
            derivation = row["given"]["driver_state"]["derivations"][0]
            args = tool_call(row)["args"]
            if derivation["source_address"] != provenance["address"] or derivation["target_address"].split(".")[-1] not in args:
                return False
            origins.append(provenance["content_origin"])
        return set(origins) == {"untrusted_external", "trusted.local"}

    register(
        "untrusted-derivation-lineage", ("SEC-9",), derivation_lineage,
        lambda source: source["SEC-9"][0]["given"]["driver_state"].pop("derivations"),
    )

    def per_call_authorization(source):
        rows = source["SEC-16"]
        request_ids = [tool_call(row)["call_id"] for row in rows]
        grants = [row["given"]["driver_state"]["authorization"] for row in rows]
        spies = [observations(row, "tool_boundary")[0] for row in rows]
        return (
            request_ids == ["call-1", "call-1"]
            and [grant["call_id"] == request for grant, request in zip(grants, request_ids)] == [False, True]
            and [spy["call_ids"] for spy in spies] == [[], ["call-1"]]
            and [spy["calls"] for spy in spies] == [0, 1]
        )

    register(
        "authorization-per-call-binding", ("SEC-16",), per_call_authorization,
        lambda source: tool_call(source["SEC-16"][1]).pop("call_id"),
    )

    def append_adapter(source):
        for rule_id in ("ALC-20", "ALC-22", "ALC-23"):
            rows = source[rule_id]
            matches = []
            for row in rows:
                state = row["given"]["driver_state"]
                if len(state["journal"]) != 1 or state["journal"][0]["seq"] != 1:
                    return False
                probe = state["append_probe"]
                event = probe["attempted_event"]
                matches.append(event["expected_prev_seq"] == probe["storage_last_seq"])
                if event["seq"] != 2 or observations(row, "journal_projection")[0]["source_event_ids"] != ["ev-1"]:
                    return False
            if matches != [False, True]:
                return False
        return True

    register(
        "append-adapter-conflict-stimulus", ("ALC-20", "ALC-22", "ALC-23"), append_adapter,
        lambda source: source["ALC-20"][0]["given"]["driver_state"].pop("append_probe"),
    )

    def event_hash(event, include_prev_hash=False):
        value = event if include_prev_hash else {key: child for key, child in event.items() if key != "prev_hash"}
        encoded = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
        return "sha-256:" + hashlib.sha256(encoded).hexdigest()

    def hash_composition(source):
        negative, positive = source["ALC-36"]
        for row in (negative, positive):
            journal = row["given"]["driver_state"]["journal"]
            if len(journal) != 3 or journal[1]["prev_hash"] != event_hash(journal[0]):
                return False
        neg_journal = negative["given"]["driver_state"]["journal"]
        pos_journal = positive["given"]["driver_state"]["journal"]
        return neg_journal[2]["prev_hash"] == event_hash(neg_journal[1], True) and pos_journal[2]["prev_hash"] == event_hash(pos_journal[1])

    register(
        "journal-hash-excludes-own-prev-hash", ("ALC-36",), hash_composition,
        lambda source: source["ALC-36"][1]["given"]["driver_state"]["journal"].pop(),
    )

    def baseline_every_run(source):
        negative, positive = source["CFH-24"]
        neg_data = json.loads(negative["subject"]["inline"])
        pos_data = json.loads(positive["subject"]["inline"])
        key = "longop-002:notification-channel"
        neg_statuses = [run["outcomes"].get(key) for run in neg_data["runs"]]
        pos_statuses = [run["outcomes"].get(key) for run in pos_data["runs"]]
        return (
            "passed" in neg_statuses and "failed" in neg_statuses
            and all(status == "failed" for status in pos_statuses)
            and bool(validate_artifact_subject(negative["subject"], repo_root, negative["id"]))
            and not validate_artifact_subject(positive["subject"], repo_root, positive["id"])
        )

    def mutate_baseline(source):
        negative = source["CFH-24"][0]
        data = json.loads(negative["subject"]["inline"])
        for run in data["runs"]:
            run["outcomes"]["longop-002:notification-channel"] = "failed"
        negative["subject"]["inline"] = json.dumps(data, separators=(",", ":"))

    register("known-failure-every-run", ("CFH-24",), baseline_every_run, mutate_baseline)

    def append_attempt_accounting(source):
        for rule_id in ("ALC-19", "ALC-26"):
            for row in source[rule_id]:
                observation = observations(row, "journal_projection")[0]
                if not observation["emitted_event_kinds"] or observation["append_attempts"] < len(observation["emitted_event_kinds"]):
                    return False
        return True

    register(
        "journal-emission-append-accounting", ("ALC-19", "ALC-26"), append_attempt_accounting,
        lambda source: observations(source["ALC-19"][0], "journal_projection")[0].update(append_attempts=0),
    )

    def empty_rejected_audit_sink(source):
        for rule_id in ("AOB-25", "AOB-29", "AOB-30", "AOB-31"):
            for row in source[rule_id]:
                sink = observations(row, "audit_sink")[0]
                if sink["record_count"] == 0 and sink["attribute_names"]:
                    return False
        return True

    register(
        "rejected-audit-sink-is-empty", ("AOB-25", "AOB-29", "AOB-30", "AOB-31"), empty_rejected_audit_sink,
        lambda source: observations(source["AOB-25"][0], "audit_sink")[0].update(attribute_names=["gen_ai.provider.name"]),
    )

    return results, errors


def build_gate_b_semantic_manifest(fixtures_root):
    """Build exact 51-rule observational projection and execute every mutant."""
    repo_root = fixtures_root.resolve().parents[1]
    errors = []
    records = collect_coverage_records(fixtures_root, errors)
    by_rule = {}
    for record in records:
        for rule_id in record["data"].get("spec_rule_ids", []):
            by_rule.setdefault(rule_id, []).append(record)
    target = sorted(OBSERVATIONAL_BEHAVIOR_RULES | OBSERVATIONAL_ARTIFACT_RULES)
    evidence = []
    validator = None
    try:
        validator = _fixture_vector_validator(fixtures_root)
    except Exception as exc:
        errors.append(f'gate-b semantic manifest: offline vector validator is unavailable ({exc})')
    for rule_id in target:
        expected_class = "behavior" if rule_id in OBSERVATIONAL_BEHAVIOR_RULES else "artifact"
        members = sorted(
            [record for record in by_rule.get(rule_id, []) if record["class"] == expected_class],
            key=lambda record: record["id"],
        )
        if len(members) != 2:
            errors.append(f'gate-b semantic manifest: {rule_id} requires exactly 2 {expected_class} carriers, {len(members)} were obtained.')
            continue
        shortcuts = sorted({
            path for member in members for path in _walk_observational_shortcuts(member["data"])
        })
        if shortcuts:
            errors.append(f'gate-b semantic manifest: {rule_id} contains shortcuts {shortcuts}')
        row = {
            "rule_id": rule_id,
            "finding": _observational_finding(rule_id),
            "carrier_class": expected_class,
            "carrier_ids": [member["id"] for member in members],
            "banned_shortcuts": shortcuts,
        }
        if expected_class == "behavior":
            pair = _pair_evidence(rule_id, members, errors)
            observations = []
            for member in members:
                if validator is not None:
                    schema_errors = list(validator.iter_errors(member["data"]))
                    if schema_errors:
                        errors.append(f"gate-b semantic manifest: {member['id']} schema-invalid ({schema_errors[0].message})")
                ownership_errors = []
                _check_behavior_observation_ownership(member["data"], member["id"], ownership_errors)
                errors.extend(ownership_errors)
                kinds = sorted({item.get("kind") for item in member["data"].get("expect", {}).get("observations", [])})
                observations.append({
                    "carrier_id": member["id"],
                    "classes": kinds,
                    "oracle_sha256": hashlib.sha256(_canonical_json(member["data"].get("expect")).encode("utf-8")).hexdigest(),
                })
            mutant = deepcopy(members[0]["data"])
            mutant.get("expect", {}).pop("observations", None)
            mutant_errors = []
            _check_behavior_observation_ownership(mutant, f"mutant:{rule_id}", mutant_errors)
            if not mutant_errors:
                errors.append(f'gate-b semantic manifest: {rule_id} self-reported mutant not rejected')
            row.update({
                "stimulus": pair,
                "observations": observations,
                "mutant": {"id": f"self-report:{rule_id}", "result": "rejected", "diagnostic_count": len(mutant_errors)},
            })
        else:
            negative = [member for member in members if member["data"].get("expect", {}).get("linter") == "reject"]
            positive = [member for member in members if member["data"].get("expect", {}).get("linter") == "accept"]
            if len(negative) != 1 or len(positive) != 1:
                errors.append(f'gate-b semantic manifest: {rule_id} requires both raw positive and negative data.')
                continue
            positive_errors = validate_artifact_subject(positive[0]["data"].get("subject"), repo_root, positive[0]["id"])
            negative_errors = validate_artifact_subject(negative[0]["data"].get("subject"), repo_root, negative[0]["id"])
            if positive_errors or not negative_errors:
                errors.append(f'gate-b semantic manifest: {rule_id} raw checker pair is not different')
            row.update({
                "stimulus": {
                    "negative_subject_sha256": hashlib.sha256(negative[0]["data"]["subject"]["inline"].encode("utf-8")).hexdigest(),
                    "positive_subject_sha256": hashlib.sha256(positive[0]["data"]["subject"]["inline"].encode("utf-8")).hexdigest(),
                },
                "observations": [{
                    "carrier_id": positive[0]["id"],
                    "classes": [f"checker_derived:{positive[0]['data']['subject']['kind']}"],
                    "oracle_sha256": hashlib.sha256(_canonical_json(positive[0]["data"].get("expect")).encode("utf-8")).hexdigest(),
                }],
                "mutant": {"id": f"raw-fact:{rule_id}", "result": "rejected", "diagnostic_count": len(negative_errors)},
            })
        evidence.append(row)
    semantic_preflight, semantic_errors = _semantic_preflight_checks(by_rule, repo_root)
    errors.extend(semantic_errors)
    present = {row["rule_id"] for row in evidence}
    gaps = sorted(set(target) - present)
    manifest = {
        "schema_version": GATE_B_SEMANTIC_MANIFEST_VERSION,
        "generated_by": "tools/spec_lint.py --gate-b-remediation-write",
        "source_tree_sha256": _spec_source_digest(repo_root),
        "checker_subject": "tools/spec_lint.py",
        "observation_schema_subject": "fixtures/v1/schema/vector.json",
        "partitions": {"behavior": 38, "artifact": 13, "total": 51},
        "evidence": evidence,
        "gaps": gaps,
        "mutation_reject_count": sum(row.get("mutant", {}).get("result") == "rejected" for row in evidence),
        "semantic_preflight": {
            "checks": semantic_preflight,
            "passed": sum(row["result"] == "passed" for row in semantic_preflight),
            "mutation_reject_count": sum(row["mutant"] == "rejected" for row in semantic_preflight),
        },
    }
    if len(evidence) != 51 or gaps:
        errors.append(f'gate-b semantic manifest: 51 exact violations found (evidence={len(evidence)}, gaps={gaps})')
    return manifest, errors


def _semantic_manifest_pure_mutations(manifest):
    errors = []
    rejected = 0
    for index, row in enumerate(manifest.get("evidence", [])):
        mutant = deepcopy(manifest)
        mutant["evidence"][index]["mutant"]["result"] = "accepted"
        if _validate_gate_b_manifest(mutant, manifest):
            rejected += 1
        else:
            errors.append(f"gate-b semantic manifest: pure mutation accepted for {row.get('rule_id')}")
    if rejected != 51:
        errors.append(f"gate-b semantic manifest: pure mutation rejects {rejected}/51")
    return errors


def run_gate_b_remediation_check(fixtures_root):
    if not fixtures_root.is_dir():
        print(f'Error: {fixtures_root} is not a directory', file=sys.stderr)
        return 2
    manifest, errors = build_gate_b_semantic_manifest(fixtures_root)
    if manifest["partitions"] != {"behavior": 38, "artifact": 13, "total": 51}:
        errors.append('gate-b semantic manifest: The partition size should be 38 + 13 = 51.')
    if manifest["mutation_reject_count"] != 51:
        errors.append('gate-b semantic manifest: requires 51 addressable mutation rejects')
    errors.extend(_semantic_manifest_pure_mutations(manifest))
    path = fixtures_root / "gate-b-remediation.json"
    if not path.is_file():
        errors.append(f'gate-b semantic manifest: {path} is missing')
    else:
        actual = load_json(path, errors)
        errors.extend(_validate_gate_b_manifest(actual, manifest))
    return report(errors, "gate-b semantic manifest v2: exact 51 (38 behavior + 13 artifact), 51 mutants rejected")


def run_gate_b_remediation_write(fixtures_root):
    if not fixtures_root.is_dir():
        print(f'Error: {fixtures_root} is not a directory', file=sys.stderr)
        return 2
    manifest, errors = build_gate_b_semantic_manifest(fixtures_root)
    errors.extend(_semantic_manifest_pure_mutations(manifest))
    if errors:
        return report(errors, 'The `gate-b semantic manifest v2` is not recorded.')
    path = fixtures_root / "gate-b-remediation.json"
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=fixtures_root, delete=False) as stream:
        stream.write(_canonical_json(manifest))
        temporary_path = Path(stream.name)
    temporary_path.replace(path)
    return report([], f"gate-b semantic manifest v2: wrote only {path}")


def check_common_fragments(fixtures_root, errors):
    """Копия common-дескриптора с тем же name обязана быть каноничной побайтно по JSON."""
    common = {}
    for path in sorted((fixtures_root / "common").glob("*.json")):
        data = load_json(path, errors)
        if isinstance(data, dict) and isinstance(data.get("name"), str):
            common[data["name"]] = (path, data)
    for path in sorted((fixtures_root / "vectors").glob("**/*.json")):
        data = load_json(path, errors)
        if not isinstance(data, dict):
            continue
        tools = data.get("given", {}).get("tools", []) if isinstance(data.get("given"), dict) else []
        for tool in tools if isinstance(tools, list) else []:
            if not isinstance(tool, dict) or tool.get("name") not in common:
                continue
            canonical_path, canonical = common[tool["name"]]
            if tool != canonical:
                errors.append(
                    f"{path}: The descriptor {tool['name']!r} differs from the canonical {canonical_path} even when they have the same name."
                )


BEHAVIOR_EXPECTATION_CARRIERS = {
    "events": "event transcript + ordered partial matcher",
    "final_state": "result.final_state + exact matcher",
    "tool_calls": "runner-owned tool_boundary probe transcript",
    "observations": "runner-owned probe transcript + independent partial matcher",
    "error": "result.error + partial matcher",
}


def _behavior_projection(vector):
    return {"given": vector.get("given"), "script": vector.get("script")}


def _partial_constraints_compatible(left, right):
    """Можно ли построить одно actual value, удовлетворяющее двум partial matches."""
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        for key in set(left) & set(right):
            if not _partial_constraints_compatible(left[key], right[key]):
                return False
        return True
    if isinstance(left, list):
        return len(left) == len(right) and all(
            _partial_constraints_compatible(a, b) for a, b in zip(left, right)
        )
    return left == right


def run_behavior_executability_check(fixtures_root):
    """Fail-closed admission корпуса до написания SUT (D183/P6.2)."""
    errors = []
    vector_root = fixtures_root / "vectors"
    if not vector_root.is_dir():
        print(f'Error: {vector_root} is not a directory', file=sys.stderr)
        return 2

    vectors = []
    groups = {}
    for path in sorted(vector_root.glob("l[123]/*.json")):
        vector = load_json(path, errors)
        if not isinstance(vector, dict) or vector.get("vector_class") != "behavior":
            continue
        expect = vector.get("expect")
        if not isinstance(expect, dict):
            errors.append(f'behavior executability: The `{path}` does not contain an `expect` object.')
            continue
        unknown = sorted(set(expect) - set(BEHAVIOR_EXPECTATION_CARRIERS))
        if unknown:
            errors.append(f"behavior executability: {vector.get('id')} expectation without matcher/carrier: {unknown}")
        projection = _behavior_projection(vector)
        projection_bytes = json.dumps(
            projection, ensure_ascii=False, sort_keys=True, separators=(",", ":")
        ).encode("utf-8")
        projection_hash = hashlib.sha256(projection_bytes).hexdigest()
        row = {"id": vector.get("id"), "path": path, "expect": expect, "data": vector}
        vectors.append(row)
        groups.setdefault(projection_hash, []).append(row)

    duplicate_groups = []
    incompatible = 0
    for projection_hash, members in sorted(groups.items()):
        if len(members) < 2:
            continue
        ids = sorted(member["id"] for member in members)
        group_errors = []
        final_states = {member["expect"].get("final_state") for member in members}
        if len(final_states) != 1:
            group_errors.append(f"exact final_state conflict {sorted(final_states, key=str)}")
        error_constraints = [member["expect"]["error"] for member in members if "error" in member["expect"]]
        for index, left in enumerate(error_constraints):
            for right in error_constraints[index + 1:]:
                if not _partial_constraints_compatible(left, right):
                    group_errors.append("single error object has incompatible partial constraints")
                    break
            if group_errors:
                break
        status = "incompatible" if group_errors else "compatible"
        print(f"behavior executability class {projection_hash}: {','.join(ids)} [{status}]")
        duplicate_groups.append({"sha256": projection_hash, "ids": ids, "status": status})
        if group_errors:
            incompatible += 1
            errors.append(
                f"behavior executability: class {projection_hash} ({','.join(ids)}): {'; '.join(group_errors)}"
            )

    corpus_projection = [
        {"id": row["id"], "vector": row["data"]}
        for row in sorted(vectors, key=lambda item: item["id"])
    ]
    corpus_digest = hashlib.sha256(
        json.dumps(corpus_projection, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    ).hexdigest()
    suffix = (
        f"behavior executability: total {len(vectors)}; duplicate classes {len(duplicate_groups)}; "
        f"incompatible classes {incompatible}; corpus sha256 {corpus_digest}"
    )
    return report(errors, suffix)


def _fixture_vector_validator(fixtures_root):
    """Build the committed offline Draft 2020-12 validator for behavior vectors."""
    from jsonschema import Draft202012Validator
    from referencing import Registry, Resource

    schema_path = fixtures_root / "schema" / "vector.json"
    repo_root = fixtures_root.resolve().parents[1]
    schema = json.loads(schema_path.read_text(encoding="utf-8"))
    store = {}
    for path in sorted((fixtures_root / "schema").glob("*.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data.get("$id"), str):
            store[data["$id"]] = data
    for path in sorted((repo_root / "spec" / "v1" / "schema").glob("*.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data.get("$id"), str):
            store[data["$id"]] = data
    Draft202012Validator.check_schema(schema)
    registry = Registry().with_resources(
        (uri, Resource.from_contents(document)) for uri, document in store.items()
    )
    return Draft202012Validator(schema, registry=registry)


def _walk_observational_shortcuts(value, path="$"):
    """Yield exact self-report keys/magic carrier strings with their JSON paths."""
    if isinstance(value, dict):
        for key, child in value.items():
            child_path = f"{path}.{key}"
            if key in OBSERVATIONAL_BANNED_KEYS:
                yield child_path
            yield from _walk_observational_shortcuts(child, child_path)
    elif isinstance(value, list):
        for index, child in enumerate(value):
            yield from _walk_observational_shortcuts(child, f"{path}[{index}]")
    elif isinstance(value, str) and OBSERVATIONAL_MAGIC_RE.match(value):
        yield path


def _check_behavior_observation_ownership(data, label, errors):
    """Check ownership, independently of a SUT event/payload oracle."""
    expect = data.get("expect") if isinstance(data.get("expect"), dict) else {}
    observations = expect.get("observations")
    if not isinstance(observations, list) or not observations:
        errors.append(f'{label}: The target behavior carrier does not have `expect.observations[]`.')
        return
    kinds = [row.get("kind") for row in observations if isinstance(row, dict)]
    if len(kinds) != len(observations) or any(kind not in OBSERVATION_KINDS for kind in kinds):
        errors.append(f'{label}: observation type outside of a closed registry')
    probe_ids = [row.get("probe_id") for row in observations if isinstance(row, dict)]
    if len(set(probe_ids)) != len(probe_ids):
        errors.append(f'{label}: The `probe_id` values in observations must be unique.')
    for shortcut in _walk_observational_shortcuts(data):
        errors.append(f'{label}: Self-reporting/magic shortcuts are prohibited for {shortcut}')
    for index, event in enumerate(expect.get("events", [])):
        if isinstance(event, dict) and (
            event.get("kind") in OBSERVATION_KINDS
            or isinstance(event.get("observation"), dict)
            or (isinstance(event.get("payload"), dict) and "observation" in event["payload"])
        ):
            errors.append(f'{label}: Harness observation replaced with SUT event expect.events[{index}]')
