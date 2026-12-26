"""Regression tests for pull request path selection."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


class ScopeTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        scripts = self.root / "scripts"
        scripts.mkdir()
        self.scopes = scripts / "ci-scopes.sh"
        shutil.copy2(Path(__file__).resolve().parents[2] / "scripts/ci-scopes.sh", self.scopes)
        self.git("init", "--quiet")
        self.git("add", "scripts")
        self.commit()

    def git(self, *args: str) -> None:
        subprocess.run(["git", *args], cwd=self.root, check=True, capture_output=True)

    def commit(self) -> None:
        self.git("-c", "user.name=Scope test", "-c", "user.email=scopes@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "-qm", "snapshot")

    def test_missing_base_fails_the_job(self) -> None:
        result = subprocess.run([self.scopes, "unknown-base"], cwd=self.root, capture_output=True)
        self.assertNotEqual(result.returncode, 0)

    def test_moving_code_to_docs_keeps_its_original_scope(self) -> None:
        (self.root / "dart").mkdir()
        path = self.root / "dart" / "line\nbreak.dart"
        path.write_text("example")
        self.git("add", "dart")
        self.commit()
        docs = self.root / "docs" / "user"
        docs.mkdir(parents=True)
        self.git("mv", str(path), str(docs / "guide.md"))
        self.commit()
        output = subprocess.check_output([self.scopes, "HEAD^"], cwd=self.root, text=True)
        self.assertIn("dart=true", output.splitlines())

    def test_rust_change_activates_rust_conformance_and_tools_only(self) -> None:
        (self.root / "rust").mkdir()
        (self.root / "rust" / "lib.rs").write_text("pub fn f() {}\n", encoding="utf-8")
        self.git("add", "rust")
        self.commit()
        lines = dict(
            line.split("=", 1)
            for line in subprocess.check_output([self.scopes, "HEAD^"], cwd=self.root, text=True).splitlines()
        )
        self.assertEqual(lines["rust"], "true")
        self.assertEqual(lines["conformance"], "true")
        self.assertEqual(lines["tools"], "true")
        self.assertEqual(lines["php"], "false")
        self.assertEqual(lines["dart"], "false")

    def test_docs_only_change_skips_code_scopes(self) -> None:
        readme = self.root / "README.md"
        readme.write_text("# Docs\n", encoding="utf-8")
        self.git("add", "README.md")
        self.commit()
        lines = dict(
            line.split("=", 1)
            for line in subprocess.check_output([self.scopes, "HEAD^"], cwd=self.root, text=True).splitlines()
        )
        self.assertTrue(all(value == "false" for value in lines.values()))
