#!/usr/bin/env python3
"""Exercise the two protocol 1.1 adapters with identical raw JSONL streams."""

import argparse
import hashlib
import json
import random
import subprocess
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TAG = "agentools/hash;alg=sha256;canon=rfc8785-v1"
LIMIT = 2**53 - 1
START = '{"type":"start","harness_protocol_version":"1.1","spec_rev":"v1"}\n'
CHARS = 'abAZ01"/\\\t\n\x01é中Ж😀\ue000\u2028\u2029\u0301'
NUMBERS = [-0.0, 1.0, 1e-7, 1e-6, 1e20, 1e21, 5e-324, 1.7976931348623157e308]


def tree(rng, depth=0):
    def string():
        return "".join(rng.choices(CHARS, k=rng.randrange(12)))

    kind = rng.randrange(5 if depth >= 5 else 8)
    if kind == 0:
        return rng.choice([None, True, False])
    if kind == 1:
        return rng.randint(-LIMIT, LIMIT)
    if kind == 2:
        return rng.choice(NUMBERS)
    if kind == 3:
        return rng.uniform(-1, 1) * 10.0 ** rng.randint(-308, 308)
    if kind == 4:
        return string()
    if kind == 5:
        return [tree(rng, depth + 1) for _ in range(rng.randrange(5))]
    return {string(): tree(rng, depth + 1) for _ in range(rng.randrange(5))}


def canonical(value):
    """Independent expectations for the generated, finite safe-integer subset."""
    if isinstance(value, dict):
        keys = sorted(value, key=lambda key: key.encode("utf-16-be"))
        return "{" + ",".join(canonical(k) + ":" + canonical(value[k]) for k in keys) + "}"
    if isinstance(value, list):
        return "[" + ",".join(map(canonical, value)) + "]"
    if isinstance(value, float):
        if value == 0:
            return "0"
        if 1e-6 <= abs(value) < 1e21:
            return format(Decimal(repr(value)), "f").removesuffix(".0")
        mantissa, exponent = repr(value).split("e")
        return f"{mantissa}e{int(exponent):+d}"
    return json.dumps(value, ensure_ascii=False)


def cases(rng):
    for raw in [
        '{}', '[]', '{"0":0}', '{"0":{},"1":[]}', r'{"\ue000":1,"\ud83d\ude00":2}',
        r'{"\u2029":"x\u2028y","\u2028":"\u2029"}', r'["\ud800\udc00","\udbff\udfff"]',
        '[-9007199254740991,9007199254740991,"9007199254740993"]',
        '[-0,-0.0,1.0,1e-7,1e-6,1e20,1.0e+21]', '{"_meta":1,"confirmation_token":2}',
    ]:
        yield raw, canonical(json.loads(raw)), None
    for depth in (511, 512):
        raw = "[" * depth + "0" + "]" * depth
        yield raw, raw, None
    errors = [
        ('{"a":0,"a":1}', "duplicate_object_key"),
        (r'{"b":{"a":1,"\u0061":2}}', "duplicate_object_key"),
        (r'"\ud800"', "invalid_unicode_surrogate"),
        (r'{"\udfff":0}', "invalid_unicode_surrogate"),
        ('9007199254740992', "unsafe_integer_range"),
        ('-9007199254740993', "unsafe_integer_range"),
        ('9007199254740993', "unsafe_integer_range"),
        ('[NaN]', "invalid_json"), ('Inf', "invalid_json"), ('-Infinity', "invalid_json"),
        ('1e400', "invalid_json"),
        ("[" * 513 + "0" + "]" * 513, "maximum_depth_exceeded"),
    ]
    for raw, code in errors:
        yield raw, None, code
    while True:
        if rng.randrange(100) == 0:
            raw, code = rng.choice(errors)
            yield '{"bad":' + raw + ',"other":' + json.dumps(tree(rng)) + '}', None, code
        else:
            value = [tree(rng) for _ in range(rng.randint(2, 5))] if rng.randrange(2) else tree(rng)
            yield json.dumps(value, ensure_ascii=rng.choice([True, False])), canonical(value), None


def envelope(payload):
    return '{"domain":"canon","hash_domain":"' + TAG + '","payload":' + payload + ',"tenant_id":"t"}'


def request(key, raw, golden):
    # Insert raw input verbatim. Decoding it here would silently erase duplicate names.
    return ('{"type":"golden_pair","vector_id":"' + key + '","input":' + raw
            + ',"golden":' + json.dumps(golden) + '}\n'
            + '{"type":"run","vector_id":"' + key + '","vector":{}}\n')


def rust_adapter():
    # Resolve Cargo's actual output path once, including custom target directories.
    build = subprocess.run(
        ["cargo", "build", "--quiet", "--message-format=json", "--manifest-path", "rust/Cargo.toml",
         "-p", "agentools-conformance"],
        cwd=ROOT, stdout=subprocess.PIPE, check=True,
    )
    for line in build.stdout.splitlines():
        artifact = json.loads(line)
        if artifact.get("executable") and artifact["target"]["name"] == "agentools-conformance":
            return artifact["executable"]
    raise RuntimeError("Cargo did not produce the conformance adapter")


def check_batch(commands, stream, expected, error):
    for name, command in commands.items():
        result = subprocess.run(command, cwd=ROOT, input=stream.encode(), capture_output=True, timeout=60)
        # Both CLIs terminate on malformed intake. Only the last request may be invalid.
        status, diagnostic = 0, b""
        if error:
            if name == "rust":
                status, diagnostic = 1, f'Error: "{error}"\n'.encode()
            else:
                status, diagnostic = 2, f"php sdk adapter: {error}\n".encode()
        if (result.returncode, result.stderr) != (status, diagnostic):
            raise ValueError(f"{name}: expected exit {status} {diagnostic!r}, "
                             f"got {result.returncode} {result.stderr[:500]!r}")
        # Split only on LF. U+2028 and U+2029 are ordinary data here.
        lines = result.stdout.split(b"\n")
        if lines.pop() or len(lines) != len(expected) + 1 or json.loads(lines[0])["type"] != "ready":
            raise ValueError(f"{name}: malformed or incomplete batch")
        for (key, golden, outcome), line in zip(expected, lines[1:], strict=True):
            reply = json.loads(line)
            if (reply["type"] != "result" or reply["vector_id"] != key
                    or reply["outcome"] != outcome or reply["canonical"].encode() != golden.encode()):
                raise ValueError(f"{name} {key}: expected {golden!r}, got {reply!r}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=20261214)
    parser.add_argument("--cases", type=int, default=10000)
    args = parser.parse_args()
    if args.cases < 1:
        parser.error("--cases must be positive")
    commands = {
        "rust": [rust_adapter()],
        "php": ["php", "php/conformance/adapter.php"],
    }
    inputs = cases(random.Random(args.seed))
    # A deliberately wrong golden must never replace the computed bytes (L1).
    stream = START + request("control", "{}", "[]")
    expected = [("control", "{}", "failed")]
    rejected = hashes = 0
    for index in range(1, args.cases + 1):
        raw, jcs, error = next(inputs)
        key = str(index)
        stream += request(key, raw, jcs or "")
        if error:
            rejected += 1
        else:
            expected.append((key, jcs, "completed"))
            # Both fingerprint implementations hash the entire envelope, since
            # protocol exclusions apply only at the top level, outside payload.
            digest = "sha-256:" + hashlib.sha256(envelope(jcs).encode()).hexdigest()
            stream += request(key + "-hash", envelope(raw), digest)
            if raw.startswith("[" * 512):
                # The payload is legal by itself. The tagged receipt adds one level.
                error = "maximum_depth_exceeded"
            else:
                expected.append((key + "-hash", digest, "completed"))
                hashes += 1
        if error or len(expected) >= 512 or index == args.cases:
            try:
                check_batch(commands, stream, expected, error)
            except ValueError as exc:
                raise SystemExit(f"seed={args.seed} batch ending at case {index}: {exc}") from exc
            stream, expected = START, []
    print(f"seed={args.seed} fuzz_cases={args.cases} rejected={rejected} hashes={hashes} fuzz_mismatches=0")


if __name__ == "__main__":
    main()
