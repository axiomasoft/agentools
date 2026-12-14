"""Reject non-portable patterns and schemas outside Draft 2020-12."""

import json
import re
import sys
from pathlib import Path

DRAFT = "https://json-schema.org/draft/2020-12/schema"
# Skip escaped punctuation and character classes before examining operators.
TOKENS = re.compile(
    r"(?P<unsupported>\\(?:[1-9]|[kg][<{']?|0[0-9])|\(\?(?:[=!>]|<[=!]|P=|R|\())"
    r"|\\.|\[(?:\\.|[^\\\]])*\]"
)


def check_pattern(pattern, path):
    if not isinstance(pattern, str):
        yield f"{path}: expected a string pattern"
    elif any(m.lastgroup == "unsupported" for m in TOKENS.finditer(pattern)):
        yield f"{path}: non-portable regex {pattern!r}"
    else:
        try:
            re.compile(pattern)
        except re.error as error:
            yield f"{path}: {error}"


def walk(schema, path):
    if not isinstance(schema, dict):
        return
    for name, value in schema.items():
        child = f"{path}/{name}"
        if name == "pattern":
            yield from check_pattern(value, child)
        elif name in ("$defs", "properties", "patternProperties", "dependentSchemas"):
            for key, sub in value.items():
                if name == "patternProperties":
                    yield from check_pattern(key, child)
                yield from walk(sub, f"{child}/{key}")
        elif name in ("allOf", "anyOf", "oneOf", "prefixItems"):
            for i, sub in enumerate(value):
                yield from walk(sub, f"{child}/{i}")
        elif name in ("if", "then", "else", "not", "items", "contains", "propertyNames",
                      "additionalProperties", "unevaluatedItems", "unevaluatedProperties",
                      "contentSchema"):
            yield from walk(value, child)


def lint(path):
    try:
        schema = json.loads(Path(path).read_text(encoding="utf-8"))
        # The schema directory also contains a federation lock data document.
        if path.endswith(".lock.json") and isinstance(schema, dict) and "$schema" not in schema:
            return
        if not isinstance(schema, dict) or schema.get("$schema") != DRAFT:
            yield f"{path}: expected {DRAFT}"
        yield from walk(schema, path)
    except (ValueError, OSError, TypeError, AttributeError) as error:
        yield f"{path}: {error}"


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: lint_portable_schemas.py SCHEMA ...")
    errors = [error for path in sys.argv[1:] for error in lint(path)]
    for error in errors:
        print(error, file=sys.stderr)
    sys.exit(bool(errors))
