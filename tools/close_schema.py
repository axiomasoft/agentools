#!/usr/bin/env python3
"""Generate or verify the closed authoring variant of the published wire schemas.

Run with <revision_dir> --write to generate schema/authoring or --check to
verify it. DR-02 list B applies unevaluatedProperties: false at the outer
composition boundary and additionalProperties: false to leaf object schemas
without allOf or $ref. The implementation uses only the standard library and
resolves references offline."""
import json
import re
import sys
from pathlib import Path

# Ключевые слова, делающие узел КОМПОЗИЦИЕЙ: они приносят в узел свойства извне
# (in-place applicators 2020-12), поэтому закрывать такой узел можно только
# `unevaluatedProperties`, который видит аннотации всех применённых подсхем.
COMPOSITION_KEYWORDS = ("allOf", "anyOf", "oneOf", "$ref")

# Признаки объектной схемы. `type: object` может отсутствовать (схемы ревизии
# опираются на `properties`), поэтому смотрим на оба носителя формы.
OBJECT_MARKERS = ("properties", "patternProperties")

# Позиции, в которые генератор спускается у ЛИСТОВОГО объекта. Ветви композиции
# (`allOf`/`anyOf`/`oneOf`) в этот список НЕ входят намеренно — см. `_close_node`.
CHILD_SCHEMA_KEYS = ("items", "contains", "propertyNames", "additionalProperties")
CHILD_MAP_KEYS = ("properties", "patternProperties", "dependentSchemas")

# `$id` опубликованной схемы ревизии; закрытая живёт под тем же корнем + `authoring/`
# (Implementation Rules P3.1: база `authoring/` + имя файла).
SCHEMA_ID_RE = re.compile(r"^(https://agentools\.dev/schema/[^/]+/)(?:authoring/)?([^/]+)$")


class CloseSchemaError(ValueError):
    """Отказ, названный своей конструкцией: генератор НЕ подгоняет эвристику под
    схему, которую не умеет закрыть механически (Code Guidance P3.1 — такой случай
    эскалируется как граница Списка B, а не чинится по месту)."""


def _authoring_id(original, filename):
    """`$id` закрытой схемы = база опубликованной + `authoring/` + имя файла.
    `$id` вне базы ревизии (например схема пробы вне ревизии) не переписывается: у
    закрытого варианта чужого артефакта нет адреса в пространстве ревизии."""
    if not isinstance(original, str):
        return original
    match = SCHEMA_ID_RE.match(original)
    if not match:
        return original
    return f"{match.group(1)}authoring/{filename}"


def _is_schema(node):
    return isinstance(node, dict)


def _has_composition(node):
    return any(key in node for key in COMPOSITION_KEYWORDS)


def _is_object_schema(node):
    if node.get("type") == "object":
        return True
    return any(key in node for key in OBJECT_MARKERS)


def _already_closed(node):
    """Явно выставленное автором закрытие/открытие не перетирается: `additionalProperties`
    со СХЕМОЙ — это намеренно открытая map (Список A разрешает), и превращать её в
    `false` значило бы менять смысл схемы, а не закрывать её."""
    return "additionalProperties" in node or "unevaluatedProperties" in node


def _resolve_internal_ref(ref, root):
    """Резолвит только внутрифайловый указатель. Сетевой `$ref` запрещён обоими
    списками (`DR-02` §2–§3), поэтому его отсутствие здесь — не пробел, а норма."""
    if not isinstance(ref, str) or not ref.startswith("#/"):
        return None
    target = root
    for part in ref[2:].split("/"):
        if not isinstance(target, dict):
            return None
        target = target.get(part.replace("~1", "/").replace("~0", "~"))
    return target


def _describes_object(node, root, seen=None):
    """Описывает ли узел ОБЪЕКТ. `unevaluatedProperties` имеет смысл только для
    объектов: композиция `oneOf` из `const`-веток — это открытое ПЕРЕЧИСЛЕНИЕ
    значения (`DR-01` §E2), и закрывать её нечем и не от чего."""
    if not isinstance(node, dict):
        return False
    if _is_object_schema(node):
        return True
    seen = seen if seen is not None else set()
    ref = node.get("$ref")
    if isinstance(ref, str) and ref not in seen:
        seen.add(ref)
        if _describes_object(_resolve_internal_ref(ref, root), root, seen):
            return True
    for keyword in ("allOf", "anyOf", "oneOf"):
        for branch in node.get(keyword, []) or []:
            if _describes_object(branch, root, seen):
                return True
    return False


def _close_node(node, path, closed_marks, root):
    """Закрывает ОДИН узел и, если он листовой объект, спускается в его подсхемы.

    Почему не спускаемся под композицию: свойства, объявленные в одной ветви
    `allOf`, могут дополняться другой ветвью, и `additionalProperties: false`
    внутри ветви отвергал бы документ, валидный по композиции целиком. Это ровно
    антипаттерн `DR-01` §E5 («запрещён во вложенных и переиспользуемых подсхемах»),
    поэтому внешний уровень закрывается `unevaluatedProperties`, а внутренности
    остаются нетронутыми.
    """
    if not _is_schema(node):
        return

    if _has_composition(node):
        if _describes_object(node, root) and not _already_closed(node):
            node["unevaluatedProperties"] = False
            closed_marks.append((path or "<root>", "unevaluatedProperties"))
        return

    if _is_object_schema(node):
        if not _already_closed(node):
            node["additionalProperties"] = False
            closed_marks.append((path or "<root>", "additionalProperties"))
        for key in CHILD_MAP_KEYS:
            container = node.get(key)
            if isinstance(container, dict):
                for name, child in container.items():
                    _close_node(child, f"{path}/{key}/{name}", closed_marks, root)
        for key in CHILD_SCHEMA_KEYS:
            child = node.get(key)
            if isinstance(child, dict):
                _close_node(child, f"{path}/{key}", closed_marks, root)
        return

    for key in CHILD_SCHEMA_KEYS:
        child = node.get(key)
        if isinstance(child, dict):
            _close_node(child, f"{path}/{key}", closed_marks, root)


def close_schema(data, filename):
    """Возвращает закрытый вариант схемы. `$defs` не трогается НИКОГДА: это по
    построению место переиспользуемых подсхем, а именно их `DR-01` §E5 запрещает
    закрывать — закрытие переиспользуемого узла отвергло бы документ у любого
    потребителя композиции, в которую он входит."""
    if not isinstance(data, dict):
        raise CloseSchemaError('The root of the diagram should be an object.')

    closed = json.loads(json.dumps(data))
    closed_marks = []
    _close_node(closed, "", closed_marks, closed)

    if not closed_marks and not _already_closed(closed):
        raise CloseSchemaError(
            'The root is neither an object schema nor a composition – there is no mechanical closure for this design (boundary of List B, DR-02 §3).'
        )

    if "$id" in closed:
        closed["$id"] = _authoring_id(closed["$id"], filename)
    return closed


def render(data):
    """Детерминированный вид: сортировка ключей, отступ 2, LF, ровно один
    завершающий перевод строки. Свежесть производного артефакта проверяется
    побайтным diff'ом (`--check`), поэтому вид обязан быть функцией только входа."""
    return json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def _revision_pairs(revision_dir):
    source_dir = revision_dir / "schema"
    target_dir = revision_dir / "schema" / "authoring"
    if not source_dir.is_dir():
        raise CloseSchemaError(f'{source_dir} does not exist')
    for schema_file in sorted(source_dir.glob("*.json")):
        yield schema_file, target_dir / schema_file.name


def run_revision(revision_dir, write, errors):
    """`--write` пишет закрытые схемы, `--check` сверяет их побайтно с тем, что
    сгенерировалось бы сейчас: непустой diff = производный артефакт протух."""
    target_dir = revision_dir / "schema" / "authoring"
    produced = 0
    for source, target in _revision_pairs(revision_dir):
        try:
            data = json.loads(source.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f'{source}: Invalid JSON ({exc})')
            continue
        try:
            text = render(close_schema(data, source.name))
        except CloseSchemaError as exc:
            errors.append(f"{source}: {exc}")
            continue
        produced += 1
        if write:
            target_dir.mkdir(parents=True, exist_ok=True)
            target.write_text(text, encoding="utf-8")
        else:
            if not target.is_file():
                errors.append(f'{target}: missing closed authoring schema (run --write)')
            elif target.read_text(encoding="utf-8") != text:
                errors.append(f'{target}: differs from generator output (nonempty diff)')
    return produced


SELFTEST_CASES = [
    (
        'The external composition includes `unevaluatedProperties`.',
        {"allOf": [{"type": "object", "properties": {"id": {"type": "string"}}}]},
        {"allOf": [{"type": "object", "properties": {"id": {"type": "string"}}}],
         "unevaluatedProperties": False},
    ),
    (
        'The leaf object is closed using additionalProperties.',
        {"type": "object", "properties": {"a": {"type": "string"}}},
        {"type": "object", "properties": {"a": {"type": "string"}},
         "additionalProperties": False},
    ),
    (
        'The nested leaf object is also closed.',
        {"type": "object", "properties": {"meta": {"type": "object", "properties": {"k": {"type": "string"}}}}},
        {"type": "object", "additionalProperties": False,
         "properties": {"meta": {"type": "object", "additionalProperties": False,
                                 "properties": {"k": {"type": "string"}}}}},
    ),
    (
        'The `$defs` and composition branches are not modified (E5: reusable sub-schemas).',
        {"$ref": "#/$defs/Named",
         "$defs": {"Named": {"allOf": [{"type": "object", "properties": {"id": {"type": "string"}}}]}}},
        {"$ref": "#/$defs/Named", "unevaluatedProperties": False,
         "$defs": {"Named": {"allOf": [{"type": "object", "properties": {"id": {"type": "string"}}}]}}},
    ),
    (
        'The open map with the `additionalProperties` schema is not overwritten.',
        {"type": "object", "properties": {}, "additionalProperties": {"type": "string"}},
        {"type": "object", "properties": {}, "additionalProperties": {"type": "string"}},
    ),
    (
        'The open enumeration of a value (using `oneOf` from the `const` object) is not closed.',
        {"type": "object", "properties": {"kind": {"oneOf": [{"const": "llm"}, {"const": "tool"}]}}},
        {"type": "object", "additionalProperties": False,
         "properties": {"kind": {"oneOf": [{"const": "llm"}, {"const": "tool"}]}}},
    ),
    (
        'The `$id` is being updated to the `authoring/` base.',
        {"$id": "https://agentools.dev/schema/v1/tool-descriptor.json",
         "type": "object", "properties": {"a": {"type": "string"}}},
        {"$id": "https://agentools.dev/schema/v1/authoring/tool-descriptor.json",
         "type": "object", "properties": {"a": {"type": "string"}},
         "additionalProperties": False},
    ),
]

SELFTEST_UNCLOSABLE = {"type": "array", "items": {"type": "string"}}


def selftest():
    """Встроенные случаи: каждая ветвь алгоритма закрытия плюс идемпотентность и
    отказ на конструкции, которую механически закрыть нельзя."""
    failures = []
    for title, source, expected in SELFTEST_CASES:
        filename = Path(source.get("$id", "case.json")).name
        try:
            got = close_schema(source, filename)
        except CloseSchemaError as exc:
            failures.append(f'{title}: unexpected failure ({exc})')
            continue
        if got != expected:
            failures.append(f'{title}: Received {render(got).strip()}')
            continue
        again = close_schema(got, filename)
        if render(again) != render(got):
            failures.append(f'{title}: The operation is not idempotent.')

    try:
        close_schema(SELFTEST_UNCLOSABLE, "case.json")
    except CloseSchemaError:
        pass
    else:
        failures.append('The non-terminating structure (root-array) is not rejected.')

    if failures:
        print(f'close_schema --selftest: {len(failures)} failure(s):', file=sys.stderr)
        for failure in failures:
            print(f"  - {failure}", file=sys.stderr)
        return 1
    print(f'close_schema --selftest: OK ({len(SELFTEST_CASES) + 1} cases)')
    return 0


def usage():
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


def main():
    args = sys.argv[1:]
    if "--selftest" in args:
        return selftest()

    write = "--write" in args
    check = "--check" in args
    to_stdout = "--stdout" in args
    positional = [a for a in args if not a.startswith("--")]
    if len(positional) != 1 or sum((write, check, to_stdout)) != 1:
        return usage()

    target = Path(positional[0])
    errors = []

    if target.is_dir():
        if to_stdout:
            print('Error: `--stdout` works with a single schema file.', file=sys.stderr)
            return 2
        try:
            produced = run_revision(target, write, errors)
        except CloseSchemaError as exc:
            print(f'Error: {exc}', file=sys.stderr)
            return 2
    elif target.is_file():
        try:
            data = json.loads(target.read_text(encoding="utf-8"))
            text = render(close_schema(data, target.name))
        except json.JSONDecodeError as exc:
            print(f'{target}: Invalid JSON ({exc})', file=sys.stderr)
            return 1
        except CloseSchemaError as exc:
            print(f"{target}: {exc}", file=sys.stderr)
            return 1
        produced = 1
        if to_stdout:
            sys.stdout.write(text)
        else:
            authoring = target.parent / "authoring" / target.name
            if write:
                authoring.parent.mkdir(parents=True, exist_ok=True)
                authoring.write_text(text, encoding="utf-8")
            elif not authoring.is_file():
                errors.append(f'{authoring}: missing closed authoring schema (run --write)')
            elif authoring.read_text(encoding="utf-8") != text:
                errors.append(f'{authoring}: differs from generator output (nonempty diff)')
    else:
        print(f'Error: {target} not found', file=sys.stderr)
        return 2

    if errors:
        print(f'close_schema: {len(errors)} errors:', file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        return 1
    if not to_stdout:
        action = 'recorded' if write else 'verified'
        print(f'close_schema: OK ({action} schemas: {produced})')
    return 0


if __name__ == "__main__":
    sys.exit(main())
