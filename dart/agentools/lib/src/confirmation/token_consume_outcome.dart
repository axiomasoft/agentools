/// Final outcome recorded for a presented confirmation token. A token stays
/// `presented` (spent, outcome unknown) until one of these refines it.
enum TokenConsumeOutcome {
  authorized('authorized'),
  authorizationDenied('authorization_denied'),
  policyDenied('policy_denied');

  const TokenConsumeOutcome(this.wireValue);

  /// Value stored in `confirmation_consumed_tokens.outcome`.
  final String wireValue;
}
