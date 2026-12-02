/// Whether a commit needs separate approvals before it may run.
enum ApprovalMode { none, quorum }

final class ApprovalRequirement {
  ApprovalRequirement({
    required this.mode,
    required this.quorum,
    required this.separateFromProposer,
  }) {
    if (quorum < 1) {
      throw ArgumentError(
        'Approval requirement needs a quorum of at least one.',
      );
    }
    if (mode == ApprovalMode.none && (quorum != 1 || separateFromProposer)) {
      throw ArgumentError(
        'No-approval mode cannot select quorum or separation.',
      );
    }
  }

  factory ApprovalRequirement.none() => ApprovalRequirement(
    mode: ApprovalMode.none,
    quorum: 1,
    separateFromProposer: false,
  );

  final ApprovalMode mode;
  final int quorum;
  final bool separateFromProposer;

  bool matches(ApprovalRequirement other) =>
      mode == other.mode &&
      quorum == other.quorum &&
      separateFromProposer == other.separateFromProposer;
}
