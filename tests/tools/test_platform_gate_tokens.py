"""The batched PHP tokenizer must agree with the single-source script."""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools import platform_gate as gate  # noqa: E402

SOURCES = [
    "<?php\nnamespace A;\n// comment\nfinal class X { public function f(int $a): int { return $a + 1; } }\n",
    "<?php\n/** doc */\nfunction g(): string { return 'é'; }\n",
]


def single_source_tokens(source: str) -> list[object]:
    script = ROOT / gate.TESTING / "bin/php-tokens.php"
    result = subprocess.run(["php", str(script)], input=source, text=True, capture_output=True, check=True)
    tokens: list[object] = json.loads(result.stdout)
    return tokens


class PhpTokenBatchTests(unittest.TestCase):
    def setUp(self) -> None:
        gate._TOKEN_CACHE.clear()

    def test_batch_tokens_match_the_single_source_script(self) -> None:
        gate.prime_php_tokens(SOURCES)
        for source in SOURCES:
            self.assertEqual(gate._TOKEN_CACHE[source], single_source_tokens(source))

    def test_unparsable_source_is_not_cached_and_reports_its_path(self) -> None:
        broken = "<?php class {"
        gate.prime_php_tokens([SOURCES[0], broken])
        self.assertIn(SOURCES[0], gate._TOKEN_CACHE)
        self.assertNotIn(broken, gate._TOKEN_CACHE)
        with self.assertRaisesRegex(gate.GateError, "broken.php"):
            gate.php_tokens(ROOT, broken, "broken.php")


if __name__ == "__main__":
    unittest.main()
