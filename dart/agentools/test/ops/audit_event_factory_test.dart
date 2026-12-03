import 'dart:io';

import 'package:agentools/agentools.dart';
import 'package:agentools/agentools_testkit.dart';
import 'package:test/test.dart';

void main() {
  final schemaDirectory = _repoSchemaDirectory();

  // AOB-1, AOB-2, AOB-9; audit events live in the action journal with audit.* kinds.
  test('builds policy evaluated audit event', () async {
    final exported = <Map<String, dynamic>>[];
    final sink = _RecordingAuditSink(exported);
    final factory = AuditEventFactory(
      clock: FixedClock(DateTime.parse('2026-08-05T12:00:00Z')),
      validator: PublishedSchemaValidator(schemaDirectory),
      auditSink: sink,
    );

    final event = await factory.policyEvaluated(
      actionId: 'act-audit-1',
      seq: 2,
      expectedPrevSeq: 1,
      actor: Actor(type: 'agent', id: 'agent-1'),
      toolName: 'crm_report_list',
      sideEffect: 'read',
      verdict: 'allow',
    );

    expect(event.kind, ActionEventKind.auditPolicyEvaluated);
    expect(event.payload['tool_name'], 'crm_report_list');
    expect(exported, hasLength(1));
  });

  // AOB-3; audit events must not drive lifecycle transitions.
  test('audit events do not change reducer projection', () {
    final actor = Actor(type: 'agent', id: 'a1');
    var journal = ActionJournal([
      ActionEvent(
        eventId: 'ev-1',
        actionId: 'act-1',
        seq: 1,
        expectedPrevSeq: 0,
        timestamp: '2026-08-05T10:00:00+00:00',
        actor: actor,
        kind: ActionEventKind.actionCreated,
        eventVersion: 1,
        specRevision: 'v1',
        payload: const {},
      ),
    ]);
    journal = journal.append(
      ActionEvent(
        eventId: 'ev-2',
        actionId: 'act-1',
        seq: 2,
        expectedPrevSeq: 1,
        timestamp: '2026-08-05T10:00:01+00:00',
        actor: actor,
        kind: ActionEventKind.auditPolicyEvaluated,
        eventVersion: 1,
        specRevision: 'v1',
        payload: {
          'tool_name': 'demo',
          'side_effect': 'read',
          'verdict': 'allow',
        },
      ),
    );

    expect(journal.state().status, ActionStatus.created);
  });

  // AOB-10, AOB-15; cost audit stores integer minor units and currency.
  test('builds cost recorded audit event', () async {
    final factory = AuditEventFactory(
      clock: FixedClock(DateTime.parse('2026-08-05T12:00:00Z')),
    );
    final payload = CostRecorder().costPayload(100, 50, 'USD', 'pt-v1', {
      'input_minor': 2,
      'output_minor': 3,
    });
    final event = await factory.costRecorded(
      actionId: 'act-1',
      seq: 3,
      expectedPrevSeq: 2,
      actor: Actor(type: 'agent', id: 'a1'),
      costPayload: payload,
    );

    expect(event.kind, ActionEventKind.auditCostRecorded);
    expect(event.payload['amount_minor'], 350);
    expect(event.payload['currency'], 'USD');
  });

  test('rejects forbidden payload fields', () async {
    final factory = AuditEventFactory(
      clock: FixedClock(DateTime.parse('2026-08-05T12:00:00Z')),
    );
    await expectLater(
      factory.costRecorded(
        actionId: 'act-1',
        seq: 3,
        expectedPrevSeq: 2,
        actor: Actor(type: 'agent', id: 'a1'),
        costPayload: {'token': 'secret'},
      ),
      throwsA(isA<EventStoreFailure>()),
    );
  });
}

String _repoSchemaDirectory() {
  final candidates = <String>[
    '../../spec/v1/schema',
    '../../../spec/v1/schema',
  ];
  if (Platform.script.isScheme('file')) {
    final testDir = File(Platform.script.toFilePath()).parent.path;
    candidates.insert(0, '$testDir/../../../../spec/v1/schema');
  }
  for (final candidate in candidates) {
    if (Directory(candidate).existsSync()) {
      return candidate;
    }
  }
  throw StateError('Cannot locate published schema directory.');
}

final class _RecordingAuditSink implements AuditSink {
  _RecordingAuditSink(this.exported);

  final List<Map<String, dynamic>> exported;

  @override
  Future<void> export(Map<String, dynamic> auditEvent) async {
    exported.add(auditEvent);
  }
}
