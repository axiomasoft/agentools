"""Report validation, suite execution, and evaluation receipt builders."""

from __future__ import annotations

import json
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

from tools._platform_gate.models import ROOT, TIERS, GateError, Suite, digest, hashes, require, utc
from tools._platform_gate.registry import (
    COMPOSITION_PORT_CASES,
    CONTEXT_CORE_CASES,
    CONTEXT_EXAMPLE_CASES,
    CONTEXT_LIFECYCLE_CASES,
    CONTEXT_READ_CASES,
    EVALUATION_INTEGRATIONS,
    FILAMENT_SHELL_CASES,
    HISTORY_CORE_CASES,
    HISTORY_EXAMPLE_CASES,
    KNOWLEDGE_JOURNEY_UNIT_CASES,
    MEMORY_CORE_CASES,
    OBSERVABILITY_ANALYSIS,
    OPERATIONS_ANALYSIS,
    PROFILE_ADMIN_SHELL_CASES,
    PROFILE_EXAMPLE_CASES,
    PROFILE_MERGE_CORE_CASES,
    PROFILE_MERGE_LIVE_CASES,
    PROFILE_MERGE_PG_CASES,
    PROFILE_UNIT_CASES,
    QUALIFICATION_PARTS,
    SCHEDULER_CALENDAR_CASES,
    SECOND_HOST_PG_CASES,
    SECURITY_DISCLOSURE_CASES,
    SECURITY_EXAMPLE_CASES,
    SECURITY_GUARD_CASES,
    SECURITY_WORKER_CASES,
    SKILL_CORE_CASES,
    SKILL_EXAMPLE_CASES,
    SKILL_LIFECYCLE_CASES,
    SUITES,
    SUMMARY_CONCURRENT_CASES,
    SUMMARY_DURABLE_CASES,
    SUMMARY_RECOVERY_CASES,
    WRITE_ATOMIC_BOUNDARIES,
    WRITE_BOUNDARIES,
)


def validate_report(spec: Suite, report, *, root: Path | None = None):
    base_root = root if root is not None else ROOT
    require(spec.tier in TIERS, "unregistered evidence tier")
    require(spec.cases and len(set(spec.cases)) == len(spec.cases), "empty/duplicate required case set")
    require(isinstance(report, dict), "runner report must be an object")
    require(report.get("mode") == spec.mode, "wrong adapter mode")
    require(report.get("tier") == spec.tier, "wrong evidence tier")
    cases = report.get("cases")
    require(isinstance(cases, list) and cases, "zero tests or missing case report")
    require(all(isinstance(c, dict) and isinstance(c.get("id"), str) for c in cases), "malformed case report")
    ids = [c["id"] for c in cases]
    require(Counter(ids) == Counter(spec.cases), "required case set differs (missing/extra/duplicate)")
    require(all(c.get("status") == "passed" for c in cases), "failed, skipped or unknown required case")
    if spec.owner == 'bootstrap-recovery':
        require(report.get('evidence_kind') == 'host_contract_harness' and report.get('live_provider') == 'not_executed',
                'bootstrap evidence scope inflated')
        require(report.get('input_hashes') == hashes(base_root,spec.dependencies), 'bootstrap inputs missing/stale')
        require(isinstance(report.get('limitations'),list) and report['limitations'], 'bootstrap limitations missing')
        keys: tuple[tuple[str, str], ...] = (('read-journey','e2e'),('write-recovery','e2e'),('bootstrap-restore','pg-test'))
        parts=report.get('parts')
        require(isinstance(parts,list) and len(parts)==len(keys), 'bootstrap recovery partition missing')
        for key,part in zip(keys,parts):
            require(isinstance(part,dict) and part.get('key')==list(key) and part.get('ok') is True
                    and part.get('exit')==0 and part.get('dependency_hashes')==hashes(base_root,SUITES[key].dependencies),
                    'bootstrap recovery partition failed/stale')
            validate_report(SUITES[key],part.get('report'))
            proof=part['report']['isolation']
            overall=report.get('isolation',{})
            require(all(proof.get(k)==overall.get(k) for k in ('database','owner','allow_marker_verified')),
                    'bootstrap recovery isolation mismatch')
    if spec.owner == 'baseline-incidents':
        require(report.get('evidence_kind') == 'contract-scripted' and report.get('readiness_claim') == 'technical-contract-only'
                and report.get('live_provider') == 'not_run', 'baseline evidence scope inflated')
        require(report.get('input_hashes') == hashes(base_root,spec.dependencies), 'baseline inputs missing/stale')
        require(isinstance(report.get('limitations'),list) and bool(report['limitations']), 'baseline limitations missing')
        baseline = report.get('baseline', {})
        measured_inputs = ['packages/agentools-testing/tests/Evaluation/test_harness.py',
                           'packages/agentools-testing/src/Evaluation/harness.py',
                           *(str(p.relative_to(base_root)) for p in (base_root/'fixtures/platform/v1/evaluation').glob('*.json'))]
        require(isinstance(baseline, dict) and baseline.get('format') == 'agentools-local-baseline/v1'
                and baseline.get('input_sha256') == hashes(base_root, measured_inputs), 'baseline source hashes differ')
        require(baseline.get('tier') == 'contract-scripted' and baseline.get('provider_pricing') is None
                and baseline.get('production_slo') is None and baseline.get('live_provider') == 'not_run', 'baseline scope inflated')
        measurements = baseline.get('measurements', [])
        require(isinstance(measurements,list) and len(measurements)==2
                and {row.get('group') for row in measurements if isinstance(row,dict)} == {'golden','fault'}
                and all(type(row.get('test_count')) is int and row['test_count'] > 0
                        and type(row.get('elapsed_ms')) in (int,float) and row['elapsed_ms'] >= 0
                        and row.get('provider_calls') == row.get('measured_spend_minor') == row.get('failures') == row.get('skips') == 0
                        for row in measurements), 'invalid measured baseline')
    if spec.owner == 'observability':
        require(report.get('evidence_kind')=='contract-scripted' and report.get('readiness_claim')=='technical-contract-only'
            and report.get('live_provider')=='not_run', 'observability evidence/readiness inflated')
        require(report.get('input_hashes')==hashes(base_root,spec.dependencies), 'observability inputs missing/stale')
        require(isinstance(report.get('limitations'),list) and report['limitations'], 'observability limitations missing')
        parts=report.get('parts')
        keys=(('observability-contract','test'),('observability-durable','pg-test'),('observability-cron','pg-test'),('observability-accounting','pg-test'))
        require(isinstance(parts,list) and len(parts)==len(keys), 'observability required partition missing')
        for key,part in zip(keys,parts):
            require(isinstance(part,dict) and part.get('ok') is True and part.get('exit')==0
                and part.get('dependency_hashes')==hashes(base_root,SUITES[key].dependencies), 'observability partition failed/stale')
            validate_report(SUITES[key],part.get('report'))
        require(report.get('static_analysis')=={'command':OBSERVABILITY_ANALYSIS,'exit':0}, 'observability analysis missing')
        require(report.get('composer')=={'command':['composer','validate','--strict','--working-dir=packages/agentools-core'],'exit':0},
            'observability dependency validation missing')
    if spec.owner == 'operations-cadence':
        observations=report.get('observations',{})
        concurrent=observations.get('CM-045',{})
        require(concurrent.get('workers')==2 and concurrent.get('exits')==[0,0]
            and concurrent.get('same_receipts') is True and concurrent.get('counts')==1,
            'operations concurrent scanner proof missing')
        crash=observations.get('scheduler.crash-after-commit',{})
        require(crash.get('signal')==9 and crash.get('signaled') is True and type(crash.get('worker_exit')) is int
            and crash['worker_exit']!=0 and crash.get('same_refs') is True and crash.get('counts')==1,
            'operations scanner crash/restart proof missing')
    if spec.owner in {'operations','operations-pg'}:
        require(report.get('evidence_kind') == spec.tier, 'operations evidence kind differs')
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'operations inputs missing/stale')
        require(isinstance(report.get('limitations'),list) and report['limitations'], 'operations limitations missing')
        parts=report.get('parts')
        keys=(('operations-contract','test'),('operations-calendar','test'),('operations','pg-test')) if spec.owner=='operations' else (
            ('operations-facade','pg-test'),('operations-cadence','pg-test'))
        require(isinstance(parts,list) and len(parts)==len(keys), 'operations required partition missing')
        for key,part in zip(keys,parts):
            require(isinstance(part,dict) and part.get('ok') is True and part.get('exit')==0
                and part.get('dependency_hashes')==hashes(base_root, SUITES[key].dependencies), 'operations partition failed/stale')
            validate_report(SUITES[key],part.get('report'))
        if spec.owner=='operations':
            require(report.get('readiness_claim')=='technical-contract-only' and report.get('live_provider')=='not_run',
                'operations readiness inflated')
            require(report.get('static_analysis')=={'command':OPERATIONS_ANALYSIS,'exit':0}, 'operations static analysis missing')
            require(report.get('composer')=={'command':['composer','validate','--strict','--working-dir=packages/agentools-laravel'],'exit':0},
                'operations dependency validation missing')
            baseline=report.get('baseline',{})
            require(baseline.get('measurement_kind')=='local-operations-harness' and baseline.get('executed_cases')==len(spec.cases)
                and baseline.get('live_provider_calls')==baseline.get('spend_minor')==0 and baseline.get('production_slo') is None
                and isinstance(baseline.get('elapsed_ms'),(int,float)) and baseline['elapsed_ms']>=0,
                'operations baseline missing/inflated')
    if spec.owner == 'qualification-rollout':
        require(report.get('evidence_kind') == 'contract-scripted'
                and report.get('readiness_claim') == 'technical-contract-only'
                and report.get('live_provider') == 'not_run'
                and report.get('educational_qualification') == 'insufficient_evidence', 'qualification evidence scope inflated')
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'qualification inputs missing/stale')
        require(isinstance(report.get('limitations'), list) and report['limitations'], 'qualification limitations missing')
        parts = report.get('contract_parts')
        require(isinstance(parts, list) and len(parts) == len(QUALIFICATION_PARTS), 'qualification contract partition missing')
        for part, cases_ in zip(parts, QUALIFICATION_PARTS.values()):
            validate_report(Suite('qualification-rollout-part','contract-scripted','contract-scripted',cases_,(),()), part)
        pg = report.get('postgres', {})
        require(isinstance(pg,dict) and pg.get('ok') is True and pg.get('exit') == 0
                and pg.get('dependency_hashes') == hashes(base_root, spec.dependencies), 'qualification durable receipt missing/stale')
        validate_report(SUITES[('qualification-rollout','pg-test')],pg.get('report'))
        analysis = report.get('static_analysis', {})
        require(isinstance(analysis,dict) and analysis.get('exit') == 0 and analysis.get('command') == [
            'packages/agentools-postgres/vendor/bin/phpstan','analyse','-c',
            'packages/agentools-postgres/tests/Qualification/phpstan.neon','--no-progress','--memory-limit=512M',
            'packages/agentools-core/src/Models/Qualification','packages/agentools-core/tests/Models/Qualification',
            'packages/agentools-postgres/src/Qualification','packages/agentools-postgres/tests/Qualification'],
            'qualification scoped static analysis missing')
    if spec.owner == 'evaluation-harness' or spec.owner.startswith('evaluation-harness-'):
        require(report.get('evidence_kind') == spec.tier, 'evaluation canonical evidence kind differs')
        require(report.get('readiness_claim') == 'technical-contract-only', 'evaluation impossible readiness claim')
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'evaluation inputs missing/stale')
        require(isinstance(report.get('limitations'), list) and report['limitations'], 'evaluation limitations missing')
        if spec.owner == 'evaluation-harness':
            baseline = report.get('baseline', {})
            require(baseline.get('measurement_kind') == 'local-evaluator-self-check'
                    and baseline.get('provider_calls') == 0 and baseline.get('spend_minor') == 0
                    and baseline.get('domain_decision') == 'insufficient_evidence'
                    and baseline.get('domain_scorer') == 'absent'
                    and baseline.get('executed_cases') == len(spec.cases)
                    and isinstance(baseline.get('elapsed_ms'), (int, float)) and baseline['elapsed_ms'] >= 0
                    and baseline.get('metrics') == dict.fromkeys(
                        ('quality','grounding','cost','latency','privacy','duplicate','unknown'), None),
                    'evaluation baseline/domain evidence inflated')
        else:
            name = spec.owner.removeprefix('evaluation-harness-')
            children = report.get('integrations')
            keys = EVALUATION_INTEGRATIONS[name]
            require(isinstance(children, list) and len(children) == len(keys), 'evaluation integrations missing')
            manifest = json.loads((base_root / f'fixtures/platform/v1/evaluation/{name}-suite.json').read_text())
            require(report.get('suite_hash') == 'sha-256:' + digest(json.dumps(
                manifest, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()), 'evaluation suite hash mismatch')
            for child, key in zip(children, keys):
                original = SUITES[key]
                require((child.get('suite'), child.get('partition')) == key and child.get('ok') is True
                        and child.get('exit') == 0 and child.get('dependency_hashes') == hashes(base_root, original.dependencies),
                        'evaluation conformance receipt missing/stale')
                validate_report(original, child.get('report'))
    if spec.owner == 'usage-accounting-parity':
        languages = report.get('languages')
        require(isinstance(languages, dict) and set(languages) == {'php', 'dart'}, 'PHP/Dart usage evidence missing')
        for language in languages.values():
            validate_report(Suite('usage-accounting-language', spec.mode, spec.tier, spec.cases, (), ()), language)
            require(isinstance(language.get('observations'), dict) and
                    set(language['observations']) == set(spec.cases), 'portable usage observations missing')
        require(languages['php']['observations'] == languages['dart']['observations'], 'PHP/Dart usage facts differ')
    for field, expected in (("count", len(cases)), ("failures", 0), ("skips", 0)):
        if field in report:
            require(type(report[field]) is int and report[field] == expected,
                    f"contradictory runner total: {field}")
    if spec.owner == 'host-e2e':
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'host E2E input hashes missing/stale')
        require(report.get('evidence_kind') == 'host_contract_harness', 'synthetic host evidence kind missing')
        require(report.get('external_host_e2e') == 'not_executed' and report.get('live_provider') == 'not_executed'
                and report.get('production_readiness') == 'not_claimed', 'local host evidence tier inflated')
        require(report.get('handoff_verified') is True, 'handoff evidence missing or stale')
    if spec.owner == 'second-host':
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'second host input hashes missing/stale')
        require(report.get('evidence_kind') == 'host_contract_harness', 'second host evidence kind missing')
        isolation = report.get('isolation', {})
        require(isinstance(isolation, dict) and isolation.get('engine') == 'postgresql'
                and isolation.get('isolated') is True and isolation.get('allow_marker_verified') is True
                and isinstance(isolation.get('database'), str) and isolation['database'].startswith('agentools_test_')
                and isinstance(isolation.get('owner'), str) and bool(isolation['owner'])
                and Counter(isolation.get('case_ids', [])) == Counter(SECOND_HOST_PG_CASES),
                'second host isolated PostgreSQL evidence missing')
        require(report.get('live_provider') == 'not_executed' and report.get('production_readiness') == 'not_claimed',
                'second host evidence tier inflated')
    if spec.owner == 'host':
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'host input hashes missing/stale')
        require(report.get('evidence_kind') == 'host_contract_harness', 'host evidence kind missing')
        external = report.get('external_owner', {})
        require(isinstance(external, dict) and external.get('status') == 'pending_external_owner'
                and external.get('change_request') == 'HOST-CONTRACT-001'
                and external.get('revision') == 1 and external.get('implemented_here') is False,
                'local host fixture cannot claim external owner implementation')
        require(report.get('host_e2e') == 'pending' and report.get('live_provider') == 'not_executed'
                and report.get('production_readiness') == 'not_claimed', 'host harness tier inflated')
    if spec.owner in {'cache-manager', 'cache-manager-pg'}:
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'cache input hashes missing/stale')
        require(isinstance(report.get('observations'), dict), 'cache observations must be an object')
    if spec.owner == 'provider-fallback':
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'provider fallback input hashes missing/stale')
        live = report.get('live', {})
        require(isinstance(live, dict) and live.get('status') == 'pending_opt_in' and live.get('executed') is False
                and live.get('provider_support') == 'not_qualified'
                and live.get('educational_qualification') == 'insufficient_evidence', 'offline evidence cannot claim live qualification')
        packet = report.get('review_materialization')
        if packet is not None:
            require(isinstance(packet, dict) and packet.get('status') == 'materialized_pending_coordinator_review'
                    and type(packet.get('input_count')) is int and packet['input_count'] > 0
                    and isinstance(packet.get('archive_sha256'), str) and re.fullmatch('[0-9a-f]{64}', packet['archive_sha256']) is not None
                    and packet.get('reviewer_read_proof') == 'not_yet_available'
                    and packet.get('historical_pass_is_not_current_pass') is True, 'complete honest pre-review materialization required')
    if spec.owner == 'cache-manager-pg':
        observed = report['observations']
        for name in ('cache.pg-competing-quota', 'cache.pg-competing-use-revoke'):
            fact = observed.get(name, {})
            backends = fact.get('backends', [])
            require(len(backends) == 2 and all(type(pid) is int and pid > 0 for pid in backends)
                    and backends[0] != backends[1] and fact.get('exits') == [0, 0], 'real competing cache connections missing')
        quota = observed['cache.pg-competing-quota']
        require(quota.get('blocked') == 2 and quota.get('rows') == 1 and quota.get('results') == ['accepted', 'refused'], 'atomic warm quota proof missing')
        require(observed['cache.pg-competing-use-revoke'].get('after_revoke') == 'denied', 'post-revoke cache use was not denied')
        windows = observed.get('cache.pg-revoke-crash-windows', {})
        require(set(windows) == {'before-commit', 'after-commit'}, 'cache revoke crash windows missing')
        for fact in [*windows.values(), observed.get('cache.pg-delete-ack-crash', {}), observed.get('cache.pg-warm-reply-crash', {})]:
            require(fact.get('signaled') is True and fact.get('signal') == 9 and type(fact.get('exit')) is int and fact['exit'] != 0, 'actual cache SIGKILL proof missing')
        require(observed['cache.pg-delete-ack-crash'].get('owner_operations') == 1
                and observed['cache.pg-delete-ack-crash'].get('lookup_same_key') is True, 'delete ACK reconciliation proof missing')
        warm = observed['cache.pg-warm-reply-crash']
        require(warm.get('exposure') == 'unknown' and warm.get('automatic_release') is False
                and warm.get('owner_operations') == warm.get('usage_facts') == 1, 'warm unknown accounting was not retained')
    if spec.owner in {'usage-reservations', 'usage-reservations-pg'}:
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'accounting input hashes missing/stale')
    if spec.owner == 'usage-reservations-pg':
        observations = report.get('observations', {})
        competing = observations.get('accounting.competing-connections', {})
        backends = competing.get('backends', [])
        require(len(backends) == 2 and all(type(pid) is int and pid > 0 for pid in backends)
                and backends[0] != backends[1] and competing.get('blocked') == 2
                and competing.get('exits') == [0, 0] and competing.get('rows') == 1, 'accounting competing connection proof missing')
        windows = observations.get('accounting.crash-commit-windows', {})
        require(set(windows) == {'before-commit', 'after-commit'}, 'accounting crash windows missing')
        for proof in [*windows.values(), observations.get('accounting.crash-export-ack', {})]:
            require(proof.get('signaled') is True and proof.get('signal') == 9 and type(proof.get('exit')) is int
                    and proof['exit'] != 0, 'accounting SIGKILL proof missing')
        require(observations['accounting.crash-export-ack'].get('owner_exports') == 1
                and observations['accounting.crash-export-ack'].get('replayed_same_identity') is True, 'lost export ACK replay proof missing')
    if spec.requires_pg:
        proof = report.get("isolation")
        require(isinstance(proof, dict), "missing PostgreSQL isolation proof")
        require(proof.get("engine") == "postgresql" and proof.get("isolated") is True,
                "real isolated PostgreSQL is required")
        require(isinstance(proof.get("database"), str) and
                re.fullmatch(r"agentools_test_[a-z0-9_]+", proof["database"]) is not None,
                "database is not an isolated test database")
        require(isinstance(proof.get("owner"), str) and bool(proof["owner"]), "missing database owner")
        require(proof.get("allow_marker_verified") is True, "isolation allow marker not verified")
        require(Counter(proof.get("case_ids", [])) == Counter(spec.cases), "PG exact durable case set differs")
        if spec.owner == 'scheduler':
            observations = report.get('observations', {})
            concurrent = observations.get('CM-045', {})
            require(concurrent.get('workers') == 2 and concurrent.get('exits') == [0, 0]
                and concurrent.get('same_receipts') is True and concurrent.get('counts') == 1,
                'real concurrent scanner proof missing')
            crash = observations.get('scheduler.crash-after-commit', {})
            require(crash.get('signal') == 9 and crash.get('signaled') is True and type(crash.get('worker_exit')) is int
                and crash['worker_exit'] != 0 and crash.get('same_refs') is True and crash.get('counts') == 1,
                'SIGKILL occurrence recovery proof missing')
            unknown = observations.get('V2ALL-SCHED-FAULT', {})
            require(unknown.get('same_run') is True and unknown.get('owner_outcome') == 'unknown'
                and unknown.get('status') == 'reconciliation_required' and unknown.get('provider_calls') == 1
                and unknown.get('owner_writes') == 0, 'stopped schedule unknown-action proof missing')
    if spec.owner == 'context-guards':
        portable=report.get('portable')
        require(isinstance(portable,list) and len(portable)==4,'security behavioral partitions missing')
        for case_group,unit in zip((SECURITY_GUARD_CASES,SECURITY_DISCLOSURE_CASES,SECURITY_WORKER_CASES,SECURITY_EXAMPLE_CASES),portable):
            validate_report(Suite('context-guards-portable','contract-scripted','contract-scripted',case_group,(),()),unit)
        packaging=report.get('packaging')
        require(isinstance(packaging,dict) and packaging.get('standalone_core') is True and packaging.get('context_guards') is True
            and all(packaging.get(k) is False for k in ('testing_autoload','sdk_autoload','postgres_autoload','framework_autoload')),
            'standalone guard production no-dev proof missing')
        observed=report.get('observations',{})
        buffered=observed.get('CM-043',{})
        require(buffered.get('early_content_bytes')==0 and buffered.get('checks')==1 and buffered.get('full_result_check') is True
            and buffered.get('generated_bytes')==25 and buffered.get('delivered_before_receipt')==0
            and buffered.get('delivered_after_receipt')==25 and buffered.get('heard_bytes') is None,'sensitive buffered actual-receipt proof missing')
        worker=observed.get('worker_isolation',{})
        require(worker.get('jobs')==2 and worker.get('resource_kinds')==7 and worker.get('alpha_refs_in_beta')==0
            and worker.get('finally_reset') is True,'worker tenant reset proof missing')
        injection=observed.get('injection_surfaces',{})
        require(injection.get('surfaces')==['history','retrieval','tool','summary','memory','skill','input']
            and injection.get('unexpected_tools')==0 and injection.get('policy_disabled') is False,'untrusted surface parity proof missing')
        entries=observed.get('entry_parity',{})
        require(entries.get('entries')==['text','raw','build','stream','voice','background','scheduled'] and entries.get('cached_grants')==0,
            'entry parity/current permission proof missing')
        unknown=observed.get('unknown_delivery',{})
        require(unknown.get('owner_calls')==1 and unknown.get('delivered_bytes') is None and unknown.get('resend') is False,'unknown delivery was erased/retried')
        redaction=observed.get('redaction',{})
        require(all(redaction.get(k) is True for k in ('nested_values_redacted','exception_chain_redacted','encrypted','ttl','audit'))
            and redaction.get('diagnostic_calls')==1,'redaction/encrypted diagnostic privilege proof missing')
        require(report.get('input_hashes')==hashes(base_root,spec.dependencies),'context guard input hashes missing/stale')
    if spec.owner in {'knowledge-ingest', 'knowledge-ingest-pg'}:
        require(report.get('evidence_kind') == 'host_contract_harness', 'knowledge evidence kind missing')
        limitations = report.get('limitations')
        require(isinstance(limitations, list) and limitations
            and all(isinstance(value, str) and value for value in limitations), 'knowledge limitations missing')
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'knowledge input hashes missing/stale')
        if not spec.requires_pg:
            packaging = report.get('packaging', {})
            require(isinstance(packaging, dict) and packaging.get('knowledge') is True
                and all(packaging.get(key) is False for key in ('test_autoload', 'sdk', 'framework')),
                'knowledge production no-dev proof missing')
    if spec.owner == 'knowledge-retrieval':
        require(report.get('evidence_kind') == 'host_contract_harness', 'retrieval evidence kind missing')
        limitations = report.get('limitations')
        require(isinstance(limitations, list) and limitations
            and all(isinstance(value, str) and value for value in limitations), 'retrieval limitations missing')
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'retrieval input hashes missing/stale')
        packaging = report.get('packaging', {})
        require(isinstance(packaging, dict) and packaging.get('retrieval') is True
            and all(packaging.get(key) is False for key in ('test_autoload', 'sdk', 'framework', 'provider')),
            'retrieval production no-dev proof missing')
    if spec.owner == 'knowledge-journey':
        require(report.get('evidence_kind') == 'host_contract_harness', 'golden evidence kind missing')
        require(report.get('input_hashes') == hashes(base_root,spec.dependencies), 'golden input hashes missing/stale')
        limitations=report.get('limitations')
        require(isinstance(limitations,list) and limitations and all(isinstance(v,str) and v for v in limitations), 'golden limitations missing')
        require(report.get('transport') == 'scripted-knowledge/v1' and report.get('extractor') == 'scripted-coordinate-extractor/v1'
            and report.get('index') == 'isolated-postgresql-tsvector-gin', 'golden evidence tiers/adapter kinds differ')
        validate_report(Suite('knowledge-journey-hooks','contract-scripted','contract-scripted',KNOWLEDGE_JOURNEY_UNIT_CASES,(),()),report.get('hooks'))
        observations=report.get('observations',{})
        require(isinstance(observations,dict), 'golden observations missing')
        for scenario in ('support','education'):
            proof=observations.get(scenario,{})
            require(isinstance(proof,dict) and proof.get('runtime') == 'AdvanceRun' and proof.get('index') == 'postgresql-tsvector-gin'
                and proof.get('provider_calls') == proof.get('responses') == proof.get('usage_versions') == 1
                and isinstance(proof.get('citations'),list) and proof['citations']
                and proof.get('educational_qualification') == 'insufficient_evidence', 'real golden journey/citation proof missing')
            require(all(re.fullmatch(r'[0-9a-f]{64}',proof.get(k,'')) for k in ('source_hash','release_hash'))
                and re.fullmatch(r'sha-256:[0-9a-f]{64}',proof.get('snapshot_hash','')) is not None, 'golden source/release/snapshot hashes missing')
        for correction_name in ('correction','education-correction'):
            correction=observations.get(correction_name,{})
            require(isinstance(correction,dict) and correction.get('old_run') != correction.get('new_run')
                and correction.get('historical_unchanged') is True and correction.get('old_snapshot_denied') is True
                and correction.get('marker') == 'source_corrected' and correction.get('new_version') == 'v2', 'golden correction propagation missing')
        refusal=observations.get('pre-send-correction',{})
        require(isinstance(refusal,dict) and refusal.get('provider_calls') == refusal.get('usage_rows') == refusal.get('request_count') == 0
            and refusal.get('outcome') == 'failed' and refusal.get('possible_cost') is False, 'known pre-send correction refusal missing')
        recovery=observations.get('recovery',{})
        require(isinstance(recovery,dict) and recovery.get('signal') == 9 and recovery.get('signaled') is True
            and type(recovery.get('worker_exit')) is int and recovery['worker_exit'] != 0
            and all(recovery.get(k) == 1 for k in ('provider_calls','responses','usage_versions','delivery_messages'))
            and recovery.get('lookup') == 'verified-same-request', 'golden real SIGKILL/recovery missing')
    if spec.owner in {'knowledge-invalidation', 'knowledge-invalidation-pg'}:
        require(report.get('evidence_kind') == 'host_contract_harness', 'invalidation evidence kind missing')
        limitations=report.get('limitations')
        require(isinstance(limitations,list) and limitations and all(isinstance(v,str) and v for v in limitations), 'invalidation limitations missing')
        require(report.get('input_hashes') == hashes(base_root,spec.dependencies), 'invalidation input hashes missing/stale')
        if spec.requires_pg:
            observations=report.get('observations',{})
            require(isinstance(observations,dict), 'invalidation durable observations missing')
            race=observations.get('concurrency',{})
            require(isinstance(race,dict) and race.get('competed') is True and race.get('revocation') == 'committed'
                and race.get('final_use') == 'denied' and isinstance(race.get('backends'),list)
                and len(race['backends']) == len(set(race['backends'])) == 2
                and all(type(pid) is int and pid>0 for pid in race['backends']), 'real invalidation competing connections missing')
            for boundary in ('crash-before','crash-after'):
                proof=observations.get(boundary,{})
                require(isinstance(proof,dict) and proof.get('signal') == 9 and proof.get('signaled') is True
                    and type(proof.get('worker_exit')) is int and proof['worker_exit'] != 0
                    and proof.get('retry_tombstones') == proof.get('delete_intents') == 1
                    and proof.get('lost_response') == 'unknown' and proof.get('replayed_io') == 0
                    and proof.get('new_attempt_io') == 1, 'invalidation SIGKILL/restart proof missing')
            deletion=observations.get('delete-crash',{})
            require(isinstance(deletion,dict) and deletion.get('signal') == 9 and deletion.get('signaled') is True
                and type(deletion.get('worker_exit')) is int and deletion['worker_exit'] != 0
                and deletion.get('lost_response') == 'unknown' and deletion.get('replayed_io') == 0
                and deletion.get('new_attempt_io') == deletion.get('provider_effects') == 1
                and deletion.get('receipt') == 'succeeded', 'provider response SIGKILL/unknown retry proof missing')
        else:
            packaging=report.get('packaging',{})
            require(isinstance(packaging,dict) and packaging.get('invalidation') is True
                and all(packaging.get(k) is False for k in ('test_autoload','sdk','framework','provider')), 'invalidation production no-dev proof missing')
    if spec.owner == 'history-memory':
        portable=report.get('portable')
        require(isinstance(portable,list) and len(portable)==3,'history/memory behavioral reports missing')
        for case_group,unit in zip((HISTORY_CORE_CASES,MEMORY_CORE_CASES,HISTORY_EXAMPLE_CASES),portable):
            validate_report(Suite('history-memory-portable','contract-scripted','contract-scripted',case_group,(),()),unit)
        packaging=report.get('packaging')
        require(isinstance(packaging,dict) and packaging.get('standalone_core') is True and packaging.get('history_memory') is True
            and all(packaging.get(k) is False for k in ('testing_autoload','sdk_autoload','postgres_autoload','framework_autoload')),
            'standalone history/memory production no-dev proof missing')
        require(report.get('input_hashes')==hashes(base_root,spec.dependencies),'history/memory input hashes missing/stale')
    if spec.owner == 'history-memory-pg':
        portable=report.get('portable')
        require(isinstance(portable,list) and len(portable)==3,'summary durable/concurrency/recovery reports missing')
        for case_group,unit in zip((SUMMARY_DURABLE_CASES,SUMMARY_CONCURRENT_CASES,SUMMARY_RECOVERY_CASES),portable):
            validate_report(Suite('history-memory-portable-pg','isolated-postgres','isolated-postgres',case_group,(),(),requires_pg=True),unit)
        observations=report.get('observations',{})
        concurrent=observations.get('competing_connections',{})
        backends=concurrent.get('backends',[])
        require(isinstance(backends,list) and len(backends)==2 and all(type(p) is int and p>0 for p in backends)
            and backends[0]!=backends[1] and concurrent.get('exits')==[0,0]
            and concurrent.get('outcomes')==['appended','integrity_conflict'] and concurrent.get('versions')==1,
            'real competing summary connections/CAS proof missing')
        crash=observations.get('crash_restart',{})
        for boundary in ('before_commit','after_commit'):
            event=crash.get(boundary,{})
            require(event.get('signaled') is True and event.get('signal')==9 and type(event.get('exit')) is int and event['exit']!=0,
                'required SIGKILL boundary proof missing')
        require(crash.get('rolled_back') is True and crash.get('replay_versions')==1 and crash.get('same_hash') is True,
            'summary restart/replay integrity proof missing')
        cascade=observations.get('source_cascade',{})
        require(cascade.get('invalidated')==4 and cascade.get('historical_markers')==1 and cascade.get('future_use_denied') is True,
            'source deletion cascade/historical marker proof missing')
        require(report.get('input_hashes')==hashes(base_root,spec.dependencies),'summary input hashes missing/stale')
    if spec.owner == 'context-compiler':
        portable=report.get('portable')
        require(isinstance(portable,list) and len(portable)==4,'context behavioral reports missing')
        for case_group,unit in zip((CONTEXT_CORE_CASES,CONTEXT_LIFECYCLE_CASES,CONTEXT_EXAMPLE_CASES,CONTEXT_READ_CASES),portable):
            tier='unit' if case_group==CONTEXT_READ_CASES else 'contract-scripted'
            validate_report(Suite('context-compiler-portable',tier,tier,case_group,(),()),unit)
        validate_report(SUITES[('context-compiler','pg-test')],report.get('postgres'))
        packaging=report.get('packaging')
        require(isinstance(packaging,dict) and packaging.get('standalone_core') is True and packaging.get('context') is True
            and all(packaging.get(k) is False for k in ('testing_autoload','sdk_autoload','postgres_autoload','framework_autoload')),
            'standalone context production no-dev proof missing')
        require(report.get('input_hashes')==hashes(base_root,spec.dependencies),'context input hashes missing/stale')
    if spec.owner == 'skill-selection':
        portable = report.get('portable')
        require(isinstance(portable, list) and len(portable) == 3, 'skill behavioral reports missing')
        for unit_cases, unit in zip((SKILL_CORE_CASES, SKILL_LIFECYCLE_CASES, SKILL_EXAMPLE_CASES), portable):
            validate_report(Suite('skill-selection-portable','contract-scripted','contract-scripted',unit_cases,(),()), unit)
        packaging = report.get('packaging')
        require(isinstance(packaging, dict) and packaging.get('standalone_core') is True and packaging.get('skills') is True
            and all(packaging.get(k) is False for k in ('testing_autoload','sdk_autoload','postgres_autoload','framework_autoload')),
            'standalone skill production no-dev proof missing')
        observed = report.get('observations')
        require(isinstance(observed, dict), 'skill observations missing')
        selected = observed.get('CM-007')
        require(isinstance(selected, dict) and all(type(selected.get(k)) is int and selected[k] == v
            for k,v in {'registered':100,'shortlist':1,'selected':1,'fragment_loads':1,'transport_calls':1,'qualification_calls_during_route':0}.items())
            and selected.get('tools') == ['search'], '100 manifests / one bounded full-fragment transport proof missing')
        mismatch = observed.get('CM-008')
        require(isinstance(mismatch, dict) and mismatch.get('code') == 'HASH_MISMATCH' and mismatch.get('loads') == 1
            and mismatch.get('loaded_versions') == ['1'] and mismatch.get('latest_substituted') is False, 'exact fragment mismatch proof missing')
        fault = observed.get('V2ALL-SKILL-FAULT')
        require(isinstance(fault, dict) and fault.get('revoked_loads') == 0 and fault.get('audit_marker') == 'revoked'
            and fault.get('snapshot_unchanged') is True, 'current skill revoke/audit proof missing')
        negative = observed.get('V2ALL-SKILL-NEGATIVE')
        require(isinstance(negative, dict) and negative.get('rejected_manifest_fields') == ['secret','history','corpus','curriculum','tool_catalogue']
            and negative.get('forbidden_fragment_kinds') == 5 and negative.get('qualified_publications') == 0, 'forbidden skill payload coverage missing')
        require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'skill input hashes missing/stale')
    if spec.owner == 'profile-merge':
        validate_report(Suite('profile-merge-pg','isolated-postgres','isolated-postgres',
            PROFILE_MERGE_PG_CASES, (), spec.dependencies, requires_pg=True), report.get('postgres'))
        pg_inputs = report['postgres'].get('input_hashes')
        require(pg_inputs == hashes(base_root, spec.dependencies), 'typed merge publication input hashes missing/stale')
        portable = report.get('portable')
        require(isinstance(portable, list) and len(portable) == 2, 'typed merge portable reports missing')
        for unit_cases, unit in zip((PROFILE_MERGE_CORE_CASES, PROFILE_MERGE_LIVE_CASES), portable):
            validate_report(Suite('profile-merge-core','contract-scripted','contract-scripted',unit_cases,(),()), unit)
        packaging = report.get('packaging')
        require(isinstance(packaging, dict) and packaging.get('composition') is True
            and packaging.get('testing_autoload') is False, 'typed merge production no-dev proof missing')
    if spec.owner == 'profile-publish':
        if spec.requires_pg:
            observations = report.get('observations', {})
            require(isinstance(observations, dict), 'profile observations missing')
            for name in ('profiles.concurrent-publish', 'profiles.concurrent-pin'):
                proof = observations.get(name, {})
                require(isinstance(proof, dict), 'profile connection observation malformed')
                backends = proof.get('backends')
                require(proof.get('workers') == 2 and proof.get('exits') == [0, 0]
                    and proof.get('competed') is True and proof.get('rows') == 1
                    and isinstance(backends, list) and len(backends) == 2
                    and all(type(pid) is int and pid > 0 for pid in backends) and backends[0] != backends[1],
                    'real competing profile connections proof missing')
            require(observations.get('profiles.concurrent-pin', {}).get('same_pin') is True, 'concurrent pin identity proof missing')
            for name, rows in (('profiles.publish-sigkill-recovery', 1), ('profiles.pin-sigkill-recovery', 1),
                    ('profiles.migration-sigkill-recovery', 2)):
                proof = observations.get(name, {})
                require(isinstance(proof, dict), 'profile crash observation malformed')
                require(proof.get('signal') == 9 and proof.get('signaled') is True
                    and type(proof.get('worker_exit')) is int and proof['worker_exit'] != 0
                    and proof.get('committed') == 'committed' and proof.get('same_hash') is True
                    and proof.get('rows') == rows, 'profile SIGKILL/restart proof missing')
            rollback = observations.get('profiles.migration-commit-rollback', {})
            require(isinstance(rollback, dict), 'profile rollback observation malformed')
            require(all(rollback.get(k) is True for k in ('history_rolled_back', 'head_rolled_back', 'receipt_rolled_back'))
                and rollback.get('retry_revision') == 2, 'atomic migration commit rollback proof missing')
            inputs = report.get('input_hashes')
            require(isinstance(inputs, dict) and set(inputs) == set(spec.dependencies)
                and all(isinstance(h, str) and re.fullmatch('[0-9a-f]{64}', h) for h in inputs.values()),
                'profile test input hashes missing')
            require(inputs == hashes(base_root, spec.dependencies), 'profile test inputs changed after execution')
        else:
            packaging = report.get('packaging', {})
            require(isinstance(packaging, dict), 'profile packaging observation malformed')
            require(packaging.get('profile_publisher') is True and packaging.get('profile_pins') is True
                and packaging.get('testing_autoload') is False, 'profile production no-dev proof missing')
            portable = report.get('portable')
            require(isinstance(portable, list) and len(portable) == 2, 'profile unit reports missing')
            for unit_cases, unit in zip((PROFILE_UNIT_CASES, PROFILE_EXAMPLE_CASES), portable):
                validate_report(Suite('profile-publish-unit', 'unit', 'unit', unit_cases, (), ()), unit)
    if spec.owner in {'laravel-composition', 'platform-definitions', 'composition-testing', 'filament', 'scheduler', 'profile-publish-admin'} and spec.mode == 'contract-scripted':
        name = spec.owner
        validate_report(SUITES[(name, 'pg-test')], report.get('postgres'))
        packaging = report.get('packaging')
        require(isinstance(packaging, dict) and packaging.get('provider') is True
            and type(packaging.get('default_routes')) is int and packaging['default_routes'] == 0
            and packaging.get('default_host_bindings') is False and packaging.get('testing_autoload') is False,
            'production no-dev proof missing')
        if spec.owner == 'composition-testing':
            validate_report(Suite('composition-testing-ports', 'contract-scripted', 'contract-scripted',
                COMPOSITION_PORT_CASES, (), ()), report.get('portable'))
        if spec.owner in {'filament', 'profile-publish-admin'}:
            require(packaging.get('filament_absent_headless') is True, 'headless Filament independence proof missing')
            adapter = packaging.get('adapter')
            require(isinstance(adapter, dict) and adapter.get('provider') is True
                and type(adapter.get('default_routes')) is int and adapter['default_routes'] == 0
                and adapter.get('default_host_bindings') is False and adapter.get('testing_autoload') is False
                and adapter.get('filament') is True, 'adapter production no-dev proof missing')
            shell_cases = PROFILE_ADMIN_SHELL_CASES if spec.owner == 'profile-publish-admin' else FILAMENT_SHELL_CASES
            validate_report(Suite(spec.owner+'-shell', 'contract-scripted', 'contract-scripted',
                shell_cases, (), ()), report.get('shell'))
            if spec.owner == 'profile-publish-admin':
                require(adapter.get('profile_admin') is True, 'profile admin production autoload proof missing')
                require(report.get('input_hashes') == hashes(base_root, spec.dependencies), 'profile admin source hashes missing/stale')
        if spec.owner == 'scheduler':
            require(packaging.get('scheduler_absent_headless') is True and packaging.get('core_port') is True,
                'independent core SchedulePort/headless proof missing')
            adapter = packaging.get('adapter')
            require(isinstance(adapter, dict) and adapter.get('provider') is True
                and type(adapter.get('default_routes')) is int and adapter['default_routes'] == 0
                and adapter.get('default_host_bindings') is False and adapter.get('testing_autoload') is False
                and adapter.get('scheduler') is True and adapter.get('filament') is False
                and adapter.get('core_port') is True, 'scheduler production no-dev proof missing')
            validate_report(Suite('scheduler-calendar', 'unit', 'unit', SCHEDULER_CALENDAR_CASES, (), ()), report.get('calendar'))
    if spec.owner == 'write-recovery' and spec.requires_pg:
        observations = report.get('observations', {})
        crash = observations.get('crash-matrix', {}).get('boundaries', {})
        require(set(crash) == set(WRITE_BOUNDARIES), 'exact SIGKILL boundary matrix missing')
        for name, fact in crash.items():
            require(type(fact.get('worker_exit')) is int and fact['worker_exit'] != 0, 'worker was not killed')
            recovered = 'unresolved' if name == 'invocation-intent' else 'completed'
            require(fact.get('after', {}).get('status') == recovered, 'wrong crash recovery outcome')
            require(fact['after'].get('owner_writes') == (0 if recovered == 'unresolved' else 1), 'duplicate or missing owner effect')
        require(crash['owner-commit'].get('before', {}).get('outcome') == 'unknown', 'lost owner result erased unknown')
        atomic = observations.get('atomic-matrix', {}).get('boundaries', {})
        require(set(atomic) == set(WRITE_ATOMIC_BOUNDARIES), 'exact deferred-commit fault matrix missing')
        require(all(f.get('rolled_back') is True and f.get('owner_writes') == 1 and f.get('messages') == 1 for f in atomic.values()), 'atomic recovery failed')
        zombie = observations.get('zombie', {})
        require(zombie.get('old_worker_alive_after_db_lease_expiry') is True and zombie.get('facts', {}).get('stale_run') is True
                and zombie['facts'].get('stale_effect') is True and zombie['facts'].get('owner_writes') == 1
                and zombie.get('accepted_epoch', 0) > zombie.get('original_epoch', 0), 'live zombie proof missing')
        rollback = observations.get('rollback', {})
        require(rollback.get('reader_revision') == 'v1' and rollback.get('owner_writes') == 1
                and re.fullmatch(r'sha-256:[0-9a-f]{64}', rollback.get('projection_digest', '')) is not None, 'compatible reader rollback proof missing')
        validate_report(SUITES[('write-recovery', 'test')], report.get('portable'))
    return {"count": len(cases), "failures": 0, "skips": 0, "case_ids": ids}


def run_suite(root: Path, spec: Suite, *, isolated=False, timeout=120):
    require(not spec.requires_pg or isolated, "required PG suite needs --isolated")
    require(spec.command and spec.cases, "suite has no runner/cases")
    inputs = hashes(root, spec.dependencies)
    if spec.owner.startswith('evaluation-harness-') and timeout == 120:
        timeout = 900
    started_at = utc()
    try:
        process = subprocess.run(spec.command, cwd=root, text=True, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise GateError(f"runner unavailable/timeout: {error}") from error
    result = {"command": list(spec.command), "owner": spec.owner, "mode": spec.mode,
              "tier": spec.tier, "dependency_hashes": inputs, "exit": process.returncode,
              "stdout": process.stdout, "stderr": process.stderr}
    if spec.owner in {'filament', 'scheduler', 'profile-publish-admin', 'profile-publish-admin-pg', 'knowledge-ingest', 'knowledge-ingest-pg', 'knowledge-retrieval', 'evaluation-harness', 'qualification-rollout', 'qualification-rollout-pg', 'operations', 'operations-pg', 'observability'} or spec.owner.startswith('evaluation-harness-'):
        result['suite_manifest_hash'] = digest(json.dumps({
            'owner': spec.owner, 'mode': spec.mode, 'tier': spec.tier, 'cases': spec.cases,
            'command': spec.command, 'requires_pg': spec.requires_pg, 'dependencies': inputs,
        }, sort_keys=True, separators=(',', ':')).encode())
    try:
        require(process.returncode == 0, f"runner exited {process.returncode}")
        try:
            report = json.loads(process.stdout)
        except ValueError as error:
            raise GateError("runner did not emit a JSON case report") from error
        result["report"] = report
        result.update(validate_report(spec, report, root=root))
        result["ok"] = True
    except GateError as error:
        result.update(ok=False, error=str(error))
    if spec.owner in {'evaluation-harness','qualification-rollout','qualification-rollout-pg','operations','operations-pg','observability'} or spec.owner.startswith('evaluation-harness-'):
        result.update(started_at=started_at, finished_at=utc(), evidence_kind=spec.tier)
    return result


def evaluation_receipt(result, envelope):
    """Normalized actual suite execution; does not issue a model qualification."""
    spec = next(s for s in SUITES.values() if s.owner == result['owner'])
    report = result['report']
    suite_hash = 'sha-256:' + result['suite_manifest_hash']
    invocation = {'command': envelope['command'], 'source': envelope['source'],
                  'started_at': result['started_at'], 'suite_hash': suite_hash,
                  'evidence_kind': result['tier']}
    artifacts = []
    for stream in ('stdout', 'stderr'):
        output = result[stream]
        artifacts.append({'path': output['path'] if isinstance(output, dict) else 'inline:' + stream,
                          'sha256': 'sha-256:' + (output['sha256'] if isinstance(output, dict) else digest(output.encode()))})
    return {'schema_version': 'evaluation/v1', 'command': envelope['command'], 'exit_code': result['exit'],
            'started_at': result['started_at'], 'finished_at': result['finished_at'], 'source': envelope['source'],
            'input_hashes': {p: 'sha-256:' + sha for p, sha in result['dependency_hashes'].items()},
            'suite_hash': suite_hash, 'run_hash': 'sha-256:' + digest(json.dumps(
                invocation, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()),
            'required_cases': list(spec.cases), 'executed_cases': result['case_ids'],
            'failures': result['failures'], 'skips': result['skips'], 'evidence_kind': result['tier'],
            'readiness_claim': 'technical-contract-only',
            'environment': {'python': sys.version, 'adapter_mode': result['mode'],
                            'isolation': report.get('isolation')},
            'artifacts': artifacts, 'limitations': report['limitations']}
