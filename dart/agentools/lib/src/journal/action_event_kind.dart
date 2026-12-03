/// Wire identity shared by lifecycle, audit, and extension records.
sealed class JournalEventKind {
  String get wire;

  static JournalEventKind fromWire(String value) =>
      ActionEventKind._byWire[value] ?? ExtensionEventKind._(value);
}

enum ActionEventKind implements JournalEventKind {
  actionCreated('action_created'),
  actionStarted('action_started'),
  inputRecorded('input_recorded'),
  epochStarted('epoch_started'),
  confirmationRequested('confirmation_requested'),
  confirmationResolved('confirmation_resolved'),
  effectRequested('effect_requested'),
  effectConfirmed('effect_confirmed'),
  effectFailed('effect_failed'),
  actionCompleted('action_completed'),
  actionFailed('action_failed'),
  taskBound('task_bound'),
  taskBindingLost('task_binding_lost'),
  cancellationRequested('cancellation_requested'),
  actionCancelled('action_cancelled'),
  auditPolicyEvaluated('audit.policy_evaluated'),
  auditCostRecorded('audit.cost_recorded'),
  auditLimitExceeded('audit.limit_exceeded'),
  auditScenarioRunFinished('audit.scenario_run_finished'),
  auditCompensationExecuted('audit.compensation_executed');

  const ActionEventKind(this.wire);
  @override
  final String wire;

  static final _byWire = {for (final kind in values) kind.wire: kind};
}

/// Preserves unrecognized kinds for upcasters and forward-compatible replay.
final class ExtensionEventKind implements JournalEventKind {
  ExtensionEventKind._(this.wire) {
    if (wire.isEmpty) throw ArgumentError.value(wire, 'wire');
  }
  @override
  final String wire;
  @override
  bool operator ==(Object other) =>
      other is ExtensionEventKind && other.wire == wire;
  @override
  int get hashCode => wire.hashCode;
}
