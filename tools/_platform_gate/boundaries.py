"""PHP tokenization, purity checks, boundary verification, and source identity."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
from pathlib import Path

from tools._platform_gate.models import CORE, ROOT, TESTING, hashes, require

# A deny-by-default language/dependency check. PHP's own tokenizer handles
# comments, strings, aliases and qualified names; candidate source is never run.
PURE_FUNCTIONS = set("checkdate get_object_vars count strlen strcmp strcasecmp str_contains str_starts_with str_ends_with "
    "substr trim ltrim rtrim strtolower strtoupper explode implode array_key_exists array_keys "
    "array_values array_map array_filter array_reduce array_unique array_merge array_diff array_intersect "
    "array_is_list array_slice in_array is_string is_int is_float is_bool is_array is_null is_object "
    "is_numeric preg_match preg_replace json_encode json_decode hash hash_equals sprintf intdiv "
    "min max abs floor ceil round sort ksort usort krsort array_reverse get_debug_type "
    "is_finite is_nan mb_strlen mb_substr bin2hex hex2bin ord chr pack unpack".split())


PURE_TYPES = set("stdClass DomainException InvalidArgumentException LogicException RuntimeException "
    "UnexpectedValueException OutOfBoundsException OverflowException UnderflowException "
    "LengthException RangeException ValueError TypeError Error Exception Throwable "
    "JsonException JsonSerializable Stringable UnitEnum BackedEnum".split())


MODULES = {
    "Common": set(), "Security": {"Common"}, "Observability": {"Common", "Security"}, "Profiles": {"Common"},
    "Context": {"Common", "Security", "Profiles"},
    "Models": {"Common", "Profiles", "Context"},
    "Actions": {"Common", "Security", "Profiles"},
    "Usage": {"Common"},
    "Budget": {"Common", "Usage"},
    "Scheduling": {"Common", "Security", "Context"},
    "Runtime": {"Common", "Security", "Profiles", "Context", "Models", "Actions", "Budget"},
}


_TOKEN_CACHE: dict[str, list] = {}


def prime_php_tokens(sources: list[str], root: Path = ROOT) -> None:
    """Tokenize all not yet cached sources in a single PHP process.

    Failures are left uncached so php_tokens() reports them with the file path.
    """
    pending = {f"k{i}": source for i, source in enumerate(dict.fromkeys(sources)) if source not in _TOKEN_CACHE}
    if not pending:
        return
    process = subprocess.run(["php", str(root / TESTING / "bin/php-tokens.php"), "--batch"], input=json.dumps(pending), text=True,
                             capture_output=True, timeout=180)
    require(process.returncode == 0, f"PHP batch tokenizer failed: {process.stderr}")
    for key, outcome in json.loads(process.stdout).items():
        if "tokens" in outcome:
            _TOKEN_CACHE[pending[key]] = outcome["tokens"]


def php_tokens(root: Path, source: str, path: str):
    cached = _TOKEN_CACHE.get(source)
    if cached is not None:
        return cached
    process = subprocess.run(["php", str(root / TESTING / "bin/php-tokens.php")],
                             input=source, text=True, capture_output=True, timeout=15)
    require(process.returncode == 0, f"PHP parse/tokenizer failed: {path}: {process.stderr}")
    tokens = json.loads(process.stdout)
    _TOKEN_CACHE[source] = tokens
    return tokens


def source_errors(root: Path, source: str, path: str):
    tokens = php_tokens(root, source, path)
    errors = []
    namespace = None
    declaration = False
    declared = set()
    for i, (kind, _value, _) in enumerate(tokens):
        if kind == "T_NAMESPACE":
            namespace = tokens[i + 1][1]
            break
    prefix = "AgenToolsPlatform\\Core\\"
    if not namespace or not namespace.startswith(prefix):
        return [f"{path}: core namespace missing or not core-owned"]
    module = namespace[len(prefix):].split("\\")[0]
    if module not in MODULES:
        return [f"{path}: unknown core module {module}"]
    relative = Path(path).parts
    if "src" in relative and relative[relative.index("src") + 1] != module:
        errors.append(f"{path}: namespace/path module mismatch")
    for i, (kind, _value, _) in enumerate(tokens[:-1]):
        if kind in {"T_CLASS", "T_INTERFACE", "T_TRAIT", "T_ENUM"}:
            declared.add(tokens[i + 1][1])
    forbidden = {"T_EVAL", "T_INCLUDE", "T_INCLUDE_ONCE", "T_REQUIRE", "T_REQUIRE_ONCE",
                 "T_EXIT", "T_ECHO", "T_PRINT", "T_GLOBAL", "T_HALT_COMPILER"}
    names = {"T_STRING", "T_NAME_QUALIFIED", "T_NAME_FULLY_QUALIFIED", "T_NAME_RELATIVE"}
    for i, (kind, value, line) in enumerate(tokens):
        prev = tokens[i - 1][0] if i else ""
        nxt = tokens[i + 1][0] if i + 1 < len(tokens) else ""
        where = f"{path}:{line}"
        if kind in forbidden or value == "`":
            errors.append(f"{where}: forbidden executable IO/dynamic token {kind}")
        if kind == "T_NAMESPACE":
            declaration = True
            continue
        if declaration:
            if value in {";", "{"}:
                declaration = False
            continue
        if kind == "T_VARIABLE" and (nxt == "(" or prev in {"T_NEW", "T_DOUBLE_COLON", "T_OBJECT_OPERATOR", "T_NULLSAFE_OBJECT_OPERATOR"}):
            errors.append(f"{where}: dynamic invocation/type is forbidden")
        if kind in {")", "]", "}"} and nxt == "(":
            errors.append(f"{where}: dynamic invocation is forbidden")
        if kind not in names:
            continue
        name = value.lstrip("\\")
        # PHP's built-in parameter-redaction attribute is syntax, not an IO dependency.
        # Keep construction, arbitrary attributes and every external class denied.
        if name == "SensitiveParameter" and prev == "T_ATTRIBUTE" and nxt == "]":
            continue
        if name.startswith(prefix):
            target = name[len(prefix):].split("\\")[0]
            if target != module and target not in MODULES[module]:
                errors.append(f"{where}: {module} cannot depend on {target}")
        elif "\\" in name:
            errors.append(f"{where}: core external dependency {name}")
        elif (value.startswith("\\") or prev in {"T_NEW", "T_EXTENDS", "T_IMPLEMENTS", "T_USE"}) and name not in PURE_TYPES | declared:
            if name.lower() not in PURE_FUNCTIONS:
                errors.append(f"{where}: unapproved type/dependency {name}")
        if nxt == "(" and prev not in {"T_FUNCTION", "T_DOUBLE_COLON", "T_OBJECT_OPERATOR", "T_NULLSAFE_OBJECT_OPERATOR", "T_NEW"}:
            if name.lower() not in PURE_FUNCTIONS:
                errors.append(f"{where}: unapproved function {name}")
    return errors


def host_source_errors(root: Path, source: str, path: str):
    """Host integration uses public ports; it cannot reach owner ORM/DB/container internals."""
    errors = []
    for kind, value, line in php_tokens(root, source, path):
        if kind not in {'T_NAME_QUALIFIED', 'T_NAME_FULLY_QUALIFIED', 'T_STRING'}:
            continue
        name = value.lstrip('\\')
        if ((re.search(r'(?:^|\\)(?:Models?|Entities|Database|Tables?|Repositories)(?:\\|$)', name, re.I)
                and not name.startswith('AgenToolsPlatform\\'))
                or re.match(r'(?:Illuminate\\)?(?:Database|Container|Support\\Facades)(?:\\|$)', name)
                or name.lower() in {'pdo', 'db', 'container', 'app', 'resolve', 'mysqli', 'pg_query'}):
            errors.append(f'{path}:{line}: host direct owner table/container dependency {name}')
    return errors


def _is_allowed_subnamespace(
    prefix: str,
    name: str,
    prior: str,
    owner: str,
    packages: dict[str, dict],
    manifest_files: dict[str, Path],
) -> bool:
    """Allow strict sub-namespace extension only for explicit dependent non-core packages."""
    if prefix == prior:
        return False
    if {name, owner} & {"agentools/platform-core", "agentools/platform-testing"}:
        return False
    if prefix.startswith(prior):
        child_prefix, child_name, parent_prefix, parent_name = prefix, name, prior, owner
    elif prior.startswith(prefix):
        child_prefix, child_name, parent_prefix, parent_name = prior, owner, prefix, name
    else:
        return False
    child_doc = packages.get(child_name, {})
    if parent_name not in (child_doc.get("require") or {}):
        return False
    parent_manifest = manifest_files.get(parent_name)
    if parent_manifest is None:
        return False
    sub = child_prefix[len(parent_prefix):].strip("\\").replace("\\", "/")
    if not sub:
        return False
    return not (parent_manifest.parent / "src" / sub).exists()


def check_boundaries(root=ROOT):
    core = root / CORE
    require((core / "composer.json").is_file(), "core manifest missing")
    sources = sorted((core / "src").rglob("*.php"))
    require(sources, "core source missing; absent code cannot prove purity")
    errors = []
    manifests = [root / "php/composer.json"]
    for base in ("packages", "extensions"):
        manifests.extend(sorted((root / base).glob("*/composer.json")))
    manifests = [p for p in manifests if p.is_file()]
    packages, prefixes, manifest_files = {}, {}, {}
    for file in manifests:
        doc = json.loads(file.read_text())
        name = doc["name"]
        if name in packages:
            errors.append(f"duplicate package owner: {name}")
        packages[name] = doc
        manifest_files[name] = file
        is_testing = name == "agentools/platform-testing"
        for prefix, paths in doc.get("autoload", {}).get("psr-4", {}).items():
            for prior, owner in prefixes.items():
                if prefix.startswith(prior) or prior.startswith(prefix):
                    if not _is_allowed_subnamespace(
                        prefix, name, prior, owner, packages, manifest_files
                    ):
                        errors.append(f"overlapping namespace owners: {owner}/{name}: {prefix}")
            prefixes[prefix] = name
            for path in paths if isinstance(paths, list) else [paths]:
                if path != "src/":
                    errors.append(f"{name}: production autoload must be src/ only")
        if name.startswith("agentools/platform-"):
            if not doc.get("autoload", {}).get("psr-4") or set(doc.get("autoload", {})) != {"psr-4"}:
                errors.append(f"{name}: production autoload needs exclusive PSR-4 source ownership")
            if doc.get("license") != "proprietary":
                errors.append(f"{name}: private license boundary changed")
            if not is_testing and any(re.search(r"testing|testkit|reference|fake", dep, re.I) for dep in doc.get("require", {})):
                errors.append(f"{name}: production requires testing/reference")
        if name == "agentools/platform-core":
            if doc.get("require") != {"php": ">=8.4"}:
                errors.append("core production dependencies must be PHP >=8.4 only")
            if doc.get("autoload") != {"psr-4": {"AgenToolsPlatform\\Core\\": "src/"}}:
                errors.append("core namespace owner differs from ADR")
        if is_testing and doc.get("autoload") != {"psr-4": {"AgenToolsPlatform\\Testing\\": "src/"}}:
            errors.append("testing namespace owner differs from ADR")
        lock = file.with_name("composer.lock")
        if lock.is_file():
            # Only production packages; packages-dev never enter a --no-dev closure.
            for package in json.loads(lock.read_text()).get("packages", []):
                if not is_testing and re.search(r"testing|testkit|reference|fake", package["name"], re.I):
                    errors.append(f"{name}: locked production dependency on testing/reference")
    for name, doc in packages.items():
        if name == "agentools/platform-testing":
            continue
        pending = list(doc.get("require", {}))
        visited = set()
        while pending:
            dependency = pending.pop()
            if dependency in visited:
                continue
            visited.add(dependency)
            if re.search(r"testing|testkit|reference|fake", dependency, re.I):
                errors.append(f"{name}: transitive production testing dependency {dependency}")
            pending.extend(packages.get(dependency, {}).get("require", {}))
    production_sources = []
    for file in manifests:
        doc = json.loads(file.read_text())
        if doc["name"].startswith("agentools/platform-") and doc["name"] != "agentools/platform-testing":
            production_sources.extend(sorted((file.parent / "src").rglob("*.php")))
    prime_php_tokens([path.read_text() for path in sources + production_sources], root)
    for source in production_sources:
        if source.is_relative_to(root / 'packages/agentools-laravel/src/Host'):
            errors.extend(host_source_errors(root, source.read_text(), str(source.relative_to(root))))
        # Unlike a Composer closure check, this catches an undeclared import.
        for kind, value, line in php_tokens(root, source.read_text(), str(source.relative_to(root))):
            if kind in {"T_NAME_QUALIFIED", "T_NAME_FULLY_QUALIFIED", "T_STRING"} and re.search(
                    r"(?:^|\\)(?:Testing|TestKit|Fake\w*|InMemory\w*)(?:\\|$)|AgenTools\\Reference(?:\\|$)", value):
                errors.append(f"{source.relative_to(root)}:{line}: production testing/fake source dependency")
    for path in sources:
        errors.extend(source_errors(root, path.read_text(), str(path.relative_to(root))))
    require(not errors, "\n".join(errors))
    paths = sorted({str(p.relative_to(root)) for p in sources + production_sources + manifests}
                   | {str(p.with_name("composer.lock").relative_to(root)) for p in manifests
                      if p.with_name("composer.lock").is_file()})
    return {"mode": "source-inspection", "tier": "unit", "cases": [
        {"id": name, "status": "passed"} for name in
        ("core-purity", "namespace-owners", "production-no-testing", "core-dependencies")],
        "dependency_hashes": hashes(root, paths),
        "limitations": ["Static source/manifests/locks inspection; no runtime guard or PG qualification."]}


def source_identity(root):
    def git(*args):
        return subprocess.run(("git", *args), cwd=root, capture_output=True, timeout=20)
    head = git("rev-parse", "HEAD")
    diff = git("diff", "HEAD", "--binary")
    other = git("ls-files", "--others", "--exclude-standard", "-z")
    require(all(p.returncode == 0 for p in (head, diff, other)), "cannot determine source revision/diff")
    dirty = hashlib.sha256(diff.stdout)
    for raw in sorted(other.stdout.split(b"\0")):
        if not raw:
            continue
        path = raw.decode()
        # Evidence is an output, never an input to its own source identity.
        if path.startswith("plans/") and "/artifacts/implementation/" in path:
            continue
        file = root / path
        if file.is_file():
            dirty.update(raw + b"\0" + hashlib.sha256(file.read_bytes()).digest())
    return {"revision": head.stdout.decode().strip(), "dirty_diff_digest": dirty.hexdigest()}
