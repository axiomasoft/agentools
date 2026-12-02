import 'action_event.dart';
import 'action_reducer.dart';
import 'action_snapshot.dart';
import 'folded_action.dart';

/// Append-only action journal. Its state is always derived by [ActionReducer].
final class ActionJournal {
  ActionJournal([List<ActionEvent> events = const []])
    : _events = List.unmodifiable(events);

  final List<ActionEvent> _events;

  List<ActionEvent> get events => _events;

  ActionJournal append(ActionEvent event, [ActionReducer? reducer]) {
    final nextEvents = [..._events, event];
    _fold(nextEvents, reducer);
    return ActionJournal(nextEvents);
  }

  FoldedAction state([ActionReducer? reducer]) => _fold(_events, reducer);

  static FoldedAction restore(
    ActionSnapshot snapshot,
    List<ActionEvent> tail, [
    ActionReducer? reducer,
  ]) {
    _assertSupportedRevision(snapshot.specRevision);
    final resolvedReducer = reducer ?? ActionReducer(specRevision: 'v1');
    var state = snapshot.state;
    for (final event in tail) {
      _assertSupportedRevision(event.specRevision);
      state = resolvedReducer.apply(state, event);
    }
    return state;
  }

  static FoldedAction _fold(List<ActionEvent> events, ActionReducer? reducer) {
    for (final event in events) {
      _assertSupportedRevision(event.specRevision);
    }
    return (reducer ?? ActionReducer(specRevision: 'v1')).fold(events);
  }

  static void _assertSupportedRevision(String specRevision) {
    if (!const {'v1'}.contains(specRevision)) {
      throw ArgumentError(
        'An action journal must declare a supported specification revision.',
      );
    }
  }
}
