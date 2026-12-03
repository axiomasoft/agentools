# Dart SDK: proposals

Changes that are too large or too cross-cutting for a cleanup branch. Each
entry names the problem, the evidence and a direction. None of them is
implemented yet.

## 5. Typed journal event kinds

**Problem.** `ActionEvent.kind`, `JournalAppender.append` and the reducer
use string literals (`'action_created'`, `'task_bound'`, ...); the reducer
keeps its own `_knownKinds` set. A typo compiles and is caught only when
the reducer rejects the event.

**Direction.** An `ActionEventKind` enum with wire values for the core
kinds, plus an explicit path for kinds introduced by upcasters, so that
appenders use the enum and the stored format stays a string.
