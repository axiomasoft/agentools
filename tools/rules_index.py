#!/usr/bin/env python3
"""Generate or check the deterministic RFC 2119 rule index for revision v1.

Pass --write or --check followed by the revision directory. Each rules.json
entry records rule_id, doc, normative_word, level, not_testable and text_digest.
The grammar and document order come from spec_lint. The SHA-256 digest covers
the rule line and all subsequent nonblank lines up to the paragraph break,
with each whitespace run normalized to a space. Entries sort by document
position and then by numeric rule identifier. No network access is required."""
import hashlib
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import spec_lint

RULE_NUMBER_RE = re.compile(r"-T?(?P<number>\d+)$")


def _rule_paragraphs(doc_text, candidate_re, rule_line_re):
    lines = doc_text.split("\n")
    for lineno, line in enumerate(lines, start=1):
        if not candidate_re.match(line):
            continue
        match = rule_line_re.match(line)
        if not match:
            continue
        paragraph = [line]
        j = lineno
        while j < len(lines) and lines[j].strip() != "":
            paragraph.append(lines[j])
            j += 1
        yield lineno, match, paragraph


def _text_digest(paragraph_lines):
    normalized = re.sub(r"\s+", " ", "\n".join(paragraph_lines)).strip()
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()


def _sort_key(entry, docs):
    doc_index = docs.index(entry["doc"])
    number = int(RULE_NUMBER_RE.search(entry["rule_id"]).group("number"))
    return (doc_index, number)


def build_index(revision_dir):
    """Строит индекс в памяти — без побочных эффектов на диске (нужно и `--write`,
    и `--check`, различается только запись результата)."""
    rev = revision_dir.resolve().name
    if rev != "v1":
        raise SystemExit(f"unknown revision {rev}")
    docs = spec_lint.DOCS_2026_09
    candidate_re = spec_lint.RULE_CANDIDATE_RE_2026_09
    rule_line_re = spec_lint.RULE_LINE_RE_2026_09
    entries = []
    for name in docs:
        doc_path = revision_dir / name
        if not doc_path.is_file():
            continue
        text = doc_path.read_text(encoding="utf-8")
        for _lineno, match, paragraph in _rule_paragraphs(text, candidate_re, rule_line_re):
            entries.append(
                {
                    "rule_id": match.group("id"),
                    "doc": name,
                    "normative_word": match.group("word"),
                    "level": match.group("level"),
                    "not_testable": match.group("reason"),
                    "text_digest": _text_digest(paragraph),
                }
            )
    entries.sort(key=lambda entry: _sort_key(entry, docs))
    return {
        "spec_rev": revision_dir.resolve().name,
        "generator": "tools/rules_index.py",
        "rules": entries,
    }


def render(index):
    """Детерминированный формат: отступ 2, LF, РОВНО один завершающий перевод
    строки — этим и проверяется `--check` побайтно."""
    return json.dumps(index, indent=2, ensure_ascii=False) + "\n"


def usage():
    print(
        'Usage:\n  python3 tools/rules_index.py --write <revision_dir>\n  python3 tools/rules_index.py --check <revision_dir>',
        file=sys.stderr,
    )
    return 2


def main():
    args = sys.argv[1:]
    if "--write" in args:
        mode = "write"
        args = [a for a in args if a != "--write"]
    elif "--check" in args:
        mode = "check"
        args = [a for a in args if a != "--check"]
    else:
        return usage()
    if len(args) != 1:
        return usage()

    revision_dir = Path(args[0])
    if not revision_dir.is_dir():
        print(f'Error: {revision_dir} is not a directory', file=sys.stderr)
        return 2

    index = build_index(revision_dir)
    rendered = render(index)
    out_path = revision_dir / "rules.json"

    if mode == "write":
        out_path.write_text(rendered, encoding="utf-8")
        print(f"rules_index: {len(index['rules'])} rules recorded in {out_path}")
        return 0

    if not out_path.is_file():
        print(f'rules_index: not found {out_path} — run --write first', file=sys.stderr)
        return 1
    current = out_path.read_text(encoding="utf-8")
    if current != rendered:
        print(f'rules_index: {out_path} differs from generated output (--check)', file=sys.stderr)
        return 1
    print(f"rules_index: OK, no discrepancies found ({len(index['rules'])} rules)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
