"""Isolated child reports for offline release-gate unit tests."""
from __future__ import annotations

import hashlib
import json
from contextlib import ExitStack, contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from types import ModuleType
from unittest.mock import patch


@contextmanager
def release_inputs(caller: ModuleType):
    from tools import private_release_gate, release_acceptance, release_consumer_gate, release_dossier

    modules = {caller, release_acceptance, release_consumer_gate, release_dossier, private_release_gate}
    source = release_acceptance.REPO
    with TemporaryDirectory() as directory, ExitStack() as stack:
        root = Path(directory)
        (root / "verification").mkdir()
        for name in ("api", "LICENSE", "verification/root"):
            (root / name).symlink_to(source / name)
        for module in modules:
            for name, value in list(vars(module).items()):
                if isinstance(value, Path) and value.is_relative_to(source):
                    stack.enter_context(patch.object(module, name, root / value.relative_to(source)))
            if hasattr(module, "git_head_sha"):
                stack.enter_context(patch.object(module, "git_head_sha", return_value="1" * 40))
        stack.enter_context(patch.object(release_acceptance.hardening_evidence, "current_phases", return_value=set()))

        def write(path, data):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(data), encoding="utf-8")

        artifacts = root / "verification/artifacts"
        for name in ("package-gate", "storage-chaos", "supply-chain-evidence", "docs", "consumer-acceptance"):
            write(artifacts / f"{name}.json", {"verdict": "red"})
        write(release_acceptance.RESOURCE_RECEIPT, {"limits": [], "verdict": "red"})
        write(release_acceptance.ADVERSARIAL_GATE, {"deferred": [
            {"id": "AV-019", "carrier": "verification/artifacts/private-rc.json"},
            {"id": "AV-020", "carrier": "verification/root/contracts/release-acceptance-v1.md"},
        ]})
        write(release_acceptance.CONFORMANCE_RECEIPT, {"namespaces": {
            name: {} for name in ("agentools", "jcs_oracle", "semantic_profile", "mcp_official")
        }})
        subjects = []
        for name in ("php-sdk", "dart-core", "dart-mcp-companion"):
            digest = hashlib.sha256(name.encode()).hexdigest()
            subjects.append({"subject_id": name, "archive_digest": {"digest": digest},
                             "content_manifest_digest": digest})
        write(release_acceptance.PRIVATE_RC, {"subjects": subjects, "verdict": "red",
                                             "av019": {"passing": True}})
        write(release_acceptance.ARTIFACT, release_acceptance.build_matrix())
        write(release_dossier.ARTIFACT, release_dossier.build_dossier())
        yield
