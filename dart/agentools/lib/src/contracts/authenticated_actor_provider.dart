import '../confirmation/authenticated_actor.dart';

abstract interface class AuthenticatedActorProvider {
  Future<AuthenticatedActor> currentActor();
}
