final class AuthorizationDecision {
  const AuthorizationDecision.allow() : isAllowed = true;
  const AuthorizationDecision.deny() : isAllowed = false;

  final bool isAllowed;
}
