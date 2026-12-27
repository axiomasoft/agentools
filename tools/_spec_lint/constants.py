"""Frozen revision profile constants, regexes, and structural inventories for spec_lint."""

from __future__ import annotations

import re

EXPECTED_SCHEMA_DIALECT = "https://json-schema.org/draft/2020-12/schema"


MD_LINK_RE = re.compile(r"\[[^\]]*\]\(([^)]+)\)")


JSON_BLOCK_RE = re.compile(r"```json\n(.*?)\n```", re.DOTALL)


EXAMPLE_COMMENT_RE = re.compile(r"^//\s*example:\s*(\S+)\s*$")


SESSION_STATES = {
    "CREATED", "RUNNING", "WAITING_INPUT", "WAITING_APPROVAL", "EXECUTING_TOOL",
    "COMPLETED", "FAILED_RETRYABLE", "FAILED_TERMINAL", "CANCELLED", "EXPIRED",
}


FIXTURE_REQUIRED_KEYS = ["id", "title", "spec_refs", "conformance_level", "given", "script", "expect"]


SCRIPT_STEP_KEYS = {"user_input", "llm_stub", "clarification_answer", "approval", "tick_seconds"}


# Ключевые слова, запрещённые В ЛЮБОМ списке: они меняют ФОРМУ документа и не
# переживают ни одного разобранного таргета (`DR-02` §2 — p04, p07 + норма §E5/§E6).
KEYWORDS_FORBIDDEN_ALWAYS = ("$dynamicRef", "$dynamicAnchor", "prefixItems")


# Список A — опубликованные схемы: провод ОТКРЫТ, закрытия нет вовсе (`DR-01` §J9).
KEYWORDS_FORBIDDEN_LIST_A = ("unevaluatedProperties",)


LEGACY_TERMS_2026_08 = (
    "initialize",
    "Mcp-Session-Id",
    "Last-Event-ID",
    "roots/",
    "sampling/",
    "logging/",
    "Dynamic Client Registration",
    "DCR",
    "HTTP+SSE",
    "SSE-resumability",
    "server-initiated",
)


LEGACY_FENCE_START = "<!-- legacy-lexicon-allowed:start -->"


LEGACY_FENCE_END = "<!-- legacy-lexicon-allowed:end -->"


LEGACY_FENCE_DOC = "00_overview.md"


RFC2119_WORDS_RE = re.compile(r"(?<![A-Za-z])(MUST NOT|MUST|SHOULD NOT|SHOULD|MAY)(?![A-Za-z])")


COVERAGE_HEADING = '## Decision coverage'


ERROR_CODE_TABLE_HEADER = '| Code | Category | Producer | When it occurs |'


# Извлечение label решения из строки таблицы покрытия: первая ячейка вида
# «§B7 (пиннинг дескриптора, …)» или «D19 (…)» — label обрывается на первом
# пробеле/скобке/бэктике, описание в скобках не часть идентификатора решения.
COVERAGE_ROW_RE = re.compile(r"^\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|\s*$")


COVERAGE_LABEL_RE = re.compile(r"^`?(?P<label>[^\s(`]+)")


DOCS_2026_08 = [
    "00_overview.md",
    "01_extension-identity.md",
    "02_tool-contract-profile.md",
    "03_action-lifecycle.md",
    "04_confirmation.md",
    "05_clarification-mrtr.md",
    "06_scenarios.md",
    "07_long-operations.md",
    "08_audit-observability.md",
    "09_idempotency-errors.md",
    "10_security.md",
    "11_conformance-harness.md",
]


DOCS_2026_09 = DOCS_2026_08 + ["12_hardening-semantics.md"]


# Маркер ↔ документ (`research/02-…` §2). Маркер чужого документа — ошибка: обе
# ревизии живут в одном репозитории и греп-ищутся одними командами.
RULE_PREFIXES_2026_08 = {
    "00_overview.md": "OVR",
    "01_extension-identity.md": "EXT",
    "02_tool-contract-profile.md": "TLP",
    "03_action-lifecycle.md": "ALC",
    "04_confirmation.md": "CNF",
    "05_clarification-mrtr.md": "CLR",
    "06_scenarios.md": "SCN",
    "07_long-operations.md": "LOP",
    "08_audit-observability.md": "AOB",
    "09_idempotency-errors.md": "IDE",
    "10_security.md": "SEC",
    "11_conformance-harness.md": "CFH",
}


RULE_PREFIXES_2026_09 = {
    **RULE_PREFIXES_2026_08,
    "12_hardening-semantics.md": "HRD",
}


RULE_LINE_RE_2026_08 = re.compile(
    r"^\*\*(?P<id>(?:OVR|EXT|TLP|ALC|CNF|CLR|SCN|LOP|AOB|IDE|SEC|CFH)-T?\d+) "
    r"\((?P<word>MUST NOT|MUST|SHOULD NOT|SHOULD|MAY), (?P<level>L1|L2|L3)"
    r"(?:, Not testable: (?P<reason>[^)]+))?\)\.\*\* (?P<text>.+)$")


# Кандидат в нормативную строку: начинается маркером ревизии. Если кандидат не
# прошёл грамматику — это ошибка, а не «просто текст»: тихого правила без уровня
# не существует (anti-regression №3).
RULE_CANDIDATE_RE_2026_08 = re.compile(
    r"^\*\*(?:OVR|EXT|TLP|ALC|CNF|CLR|SCN|LOP|AOB|IDE|SEC|CFH)-T?\d+\b")


RULE_LINE_RE_2026_09 = re.compile(
    r"^\*\*(?P<id>(?:OVR|EXT|TLP|ALC|CNF|CLR|SCN|LOP|AOB|IDE|SEC|CFH|HRD)-T?\d+) "
    r"\((?P<word>MUST NOT|MUST|SHOULD NOT|SHOULD|MAY), (?P<level>L1|L2|L3)"
    r"(?:, Not testable: (?P<reason>[^)]+))?\)\.\*\* (?P<text>.+)$")


RULE_CANDIDATE_RE_2026_09 = re.compile(
    r"^\*\*(?:OVR|EXT|TLP|ALC|CNF|CLR|SCN|LOP|AOB|IDE|SEC|CFH|HRD)-T?\d+\b")


# Матрица «документ → решения DR-01» (`research/02-p3-authoring-conventions-v1.md`
# §7 — тот же вход, что читал каждый item P3.2–P3.13 при написании своей таблицы
# покрытия). Данные — КОПИЯ решения research/02-…, не эвристика и не regex по
# прозе: расхождение матрицы с планом обязано быть видно ДИФФОМ этого файла, а не
# пересчётом какой-то формулы по markdown. Item P3.14 сверяет ЕЁ с фактическими
# таблицами `## Покрытие решений DR-01` — сводный гейт покрытия (Scope Included в).
COVERAGE_MATRIX_2026_08 = {
    "00_overview.md": ("§0", "§A3", "§C8", "§E6", "§E7", "D7", "D19"),
    "01_extension-identity.md": ("§A1", "§A2"),
    "02_tool-contract-profile.md": ("§B7", "§I2", "§E5", "§J9"),
    "03_action-lifecycle.md": ("§C1", "§C2", "§C3", "§C4", "§C5", "§C6", "§C7"),
    "04_confirmation.md": ("§B1", "§B2", "§B3", "§B4", "§B5", "§B6", "§B8", "§I4"),
    "05_clarification-mrtr.md": ("§B1",),
    "06_scenarios.md": ("§F1", "§F2", "§F3", "§F4"),
    "07_long-operations.md": ("§G1", "§G2", "§G3", "§G4", "§G5"),
    "08_audit-observability.md": ("§H1", "§H2", "§H3", "§H4", "§H5", "§D4"),
    "09_idempotency-errors.md": ("§D1", "§D2", "§D3", "§E1", "§E2", "§E3", "§E7"),
    "10_security.md": ("§I1", "§I2", "§I3", "§I4"),
    "11_conformance-harness.md": (
        "§J1", "§J2", "§J3", "§J4", "§J5", "§J6", "§J7", "§J8", "§J9", "§E4",
    ),
}


COVERAGE_MATRIX_2026_09 = {
    **COVERAGE_MATRIX_2026_08,
    "12_hardening-semantics.md": ("D7", "D8", "D9", "D10"),
}


# --- корпус `fixtures/v1/**` (`--fixtures-check`, P4.1) -------------------
# Каталог → (класс вектора, файл схемы формата, обязательные поля класса сверх общих
# шести). Три независимых пространства имён id (по каталогу), не одно на весь корпус
# (README.md §8).
FIXTURE_VECTOR_CLASSES = {
    "vectors": {"class": "behavior", "schema": "vector.json", "required": ("given", "script", "expect")},
    "static": {"class": "artifact", "schema": "static-check.json", "required": ("subject", "expect")},
    "harness": {"class": "harness", "schema": "harness-case.json", "required": ("transcript", "expect")},
}


FIXTURE_COMMON_REQUIRED = ("id", "title", "vector_class", "spec_rev", "spec_rule_ids", "conformance_level")


FIXTURE_ID_RE = re.compile(r"^[a-z][a-z0-9]*-[0-9]{3}$")


# D162/P4.16: exact semantic debt from Gate B round 2. The target set is data,
# not an id-specific branch: every listed rule must be backed by a harness-owned
# boundary observation (behavior) or independently derived checker fact (artifact).
OBSERVATIONAL_BEHAVIOR_RULES = frozenset({
    "TLP-11", "TLP-25", "ALC-2", "ALC-3", "ALC-4", "ALC-15", "ALC-18", "ALC-19",
    "ALC-20", "ALC-22", "ALC-23", "ALC-26", "ALC-28", "ALC-30", "ALC-31", "ALC-33",
    "ALC-34", "ALC-35", "ALC-36", "ALC-37", "CNF-3", "CNF-6", "CNF-8", "CLR-2",
    "CLR-8", "AOB-25", "AOB-29", "AOB-30", "AOB-31", "SEC-4", "SEC-9", "SEC-10",
    "SEC-12", "SEC-13", "SEC-14", "SEC-15", "SEC-16", "SEC-18",
})


OBSERVATIONAL_ARTIFACT_RULES = frozenset({
    "TLP-7", "TLP-12", "TLP-26", "TLP-27", "TLP-28", "TLP-30", "TLP-31", "TLP-32",
    "ALC-14", "CFH-24", "CFH-26", "CFH-51", "CFH-53",
})


OBSERVATION_KINDS = frozenset({
    "tool_boundary", "journal_projection", "audit_sink", "task_binding", "credential_boundary",
    "confirmation_boundary",
})


OBSERVATIONAL_BANNED_KEYS = frozenset({
    "projection_source", "write_back_upcast", "source_of_truth",
    "hash_input_includes_prev_hash", "chain_valid", "execution_route",
    "reject_passing_entries", "grease_allowed",
})


OBSERVATIONAL_MAGIC_RE = re.compile(r"^(?:runtime-daemon|session:|audit-record-)")


OBSERVATIONAL_ARTIFACT_KINDS = {
    "TLP-7": "tool_catalog", "TLP-12": "tool_contract_case",
    "TLP-26": "authoring_schema_profile", "TLP-27": "authoring_schema_profile",
    "TLP-28": "authoring_schema_profile", "TLP-30": "authoring_schema_profile",
    "TLP-31": "authoring_schema_profile", "TLP-32": "authoring_schema_profile",
    "ALC-14": "lifecycle_index", "CFH-24": "known_failures", "CFH-26": "known_failures",
    "CFH-51": "grease_registration", "CFH-53": "conformance_report",
}


SCHEMA_MAP_KEYWORDS = ("$defs", "definitions", "properties", "patternProperties", "dependentSchemas")


SCHEMA_ONE_KEYWORDS = (
    "items", "contains", "not", "if", "then", "else", "additionalProperties",
    "unevaluatedProperties", "propertyNames", "contentSchema",
)


SCHEMA_MANY_KEYWORDS = ("allOf", "anyOf", "oneOf", "prefixItems")


MAX_SCHEMA_DEPTH = 16


MAX_SCHEMA_SUBSCHEMAS = 256


LEVEL_ORDER = {"L1": 1, "L2": 2, "L3": 3}


REVISION_PROFILES = {
            "v1": {
        "required_docs": DOCS_2026_09,
        "schema_dirs": [("schema", "A"), ("schema/authoring", "B")],
        "schema_id_base": "https://agentools.dev/schema/v1/",
        "spec_ref_re": re.compile(
            r"^(OVR|EXT|TLP|ALC|CNF|CLR|SCN|LOP|AOB|IDE|SEC|CFH|HRD)-T?[0-9]+$"),
        "fixtures_root": "fixtures/v1",
        "min_vectors": 154,
        "fixtures_multi_class": True,
        "rule_prefixes": RULE_PREFIXES_2026_09,
        "rule_line_re": RULE_LINE_RE_2026_09,
        "rule_candidate_re": RULE_CANDIDATE_RE_2026_09,
        "keyword_lists": True,
        "legacy_terms": LEGACY_TERMS_2026_08,
        "coverage_required": True,
        "enum_single_defs": True,
        "description_no_norm": True,
        "refs_offline": True,
        "examples_structural": True,
        "coverage_matrix": True,
        "actionable_description": True,
        "namespace_domain": "agentools.dev",
        "namespace_vendor_prefix": "dev.agentools",
        "namespace_expected": {
            "domain_file_count": 32,
            "combined_file_count": 35,
        },
    },
}
