-- AgenTools Minimal 4-Table Bot Schema (SQLite 3.45+)
-- MANDATORY per-connection PRAGMAs in connection factory (never rely on defaults!):
--   PRAGMA foreign_keys = ON;
--   PRAGMA journal_mode = WAL;
--   PRAGMA synchronous = FULL;   -- REQUIRED so outbound fence rows survive power loss!
--   PRAGMA busy_timeout = 5000;
-- NEVER place SQLite WAL database on NFS/SMB network filesystems.
-- All writes use BEGIN IMMEDIATE; retry SQLITE_BUSY only at BEGIN IMMEDIATE.

CREATE TABLE IF NOT EXISTS agt_conversations (
    id              TEXT PRIMARY KEY,
    tenant_id       TEXT NOT NULL,
    bot_id          TEXT NOT NULL,
    bot_revision    INTEGER NOT NULL CHECK (bot_revision >= 1),
    external_ref    TEXT,
    policy_version  TEXT NOT NULL,
    status          TEXT NOT NULL CHECK (status IN ('active', 'closed', 'archived')),
    next_seq        INTEGER NOT NULL DEFAULT 1 CHECK (next_seq >= 1),
    created_at      TEXT NOT NULL,
    updated_at      TEXT NOT NULL
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_conversations_external
    ON agt_conversations (tenant_id, bot_id, external_ref)
    WHERE external_ref IS NOT NULL;

CREATE TABLE IF NOT EXISTS agt_messages (
    id              TEXT PRIMARY KEY,
    conversation_id TEXT NOT NULL REFERENCES agt_conversations(id) ON DELETE RESTRICT,
    seq             INTEGER NOT NULL CHECK (seq >= 1),
    role            TEXT NOT NULL CHECK (role IN ('user', 'assistant', 'system', 'tool')),
    body_ref        TEXT NOT NULL,
    source_key      TEXT,
    turn_id         TEXT REFERENCES agt_turns(id) ON DELETE RESTRICT,
    visibility      TEXT NOT NULL DEFAULT 'visible' CHECK (visibility IN ('visible', 'hidden', 'redacted')),
    created_at      TEXT NOT NULL
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_seq
    ON agt_messages (conversation_id, seq);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_source_key
    ON agt_messages (conversation_id, source_key)
    WHERE source_key IS NOT NULL;

-- Guarantees at most ONE published assistant message per turn
CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_assistant_turn
    ON agt_messages (turn_id)
    WHERE role = 'assistant' AND turn_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS agt_turns (
    id               TEXT PRIMARY KEY,
    bot_id           TEXT NOT NULL,
    bot_revision     INTEGER NOT NULL CHECK (bot_revision >= 1),
    conversation_key TEXT NOT NULL, -- agt_conversations.id locally OR canonical Chatom channel ref externally
    trigger_key      TEXT NOT NULL, -- message UUID / idempotency trigger key
    ordinal          INTEGER NOT NULL CHECK (ordinal >= 1),
    state            TEXT NOT NULL CHECK (state IN (
                         'queued', 'running', 'suspended_approval', 'suspended_budget',
                         'suspended_reconciliation', 'publishing', 'completed', 'failed', 'cancelled'
                     )),
    version          INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1),
    epoch            INTEGER NOT NULL DEFAULT 1 CHECK (epoch >= 1),
    lease_until      TEXT,
    canon_profile    TEXT NOT NULL DEFAULT 'rfc8785-v1' CHECK (canon_profile IN ('rfc8785-v1', 'legacy-2026-09-untagged')),
    policy_hash      TEXT NOT NULL,
    history_cursor   INTEGER NOT NULL CHECK (history_cursor >= 0),
    delivery_id      TEXT NOT NULL,
    published_ref    TEXT,
    result_hash      TEXT,
    created_at       TEXT NOT NULL,
    updated_at       TEXT NOT NULL
) STRICT;

-- Idempotent turn admission
CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_trigger
    ON agt_turns (bot_id, conversation_key, trigger_key);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_delivery
    ON agt_turns (delivery_id);

-- Serial active turn per (bot_id, conversation_key)
CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_active_serial
    ON agt_turns (bot_id, conversation_key)
    WHERE state IN ('running', 'publishing');

CREATE TABLE IF NOT EXISTS agt_attempts (
    id              TEXT PRIMARY KEY,
    turn_id         TEXT NOT NULL REFERENCES agt_turns(id) ON DELETE RESTRICT,
    step            INTEGER NOT NULL CHECK (step >= 1),
    attempt_no      INTEGER NOT NULL CHECK (attempt_no >= 1),
    kind            TEXT NOT NULL CHECK (kind IN ('model', 'tool', 'publish')),
    idem_class      TEXT NOT NULL CHECK (idem_class IN ('read_only', 'keyed', 'non_idempotent')),
    idem_key        TEXT NOT NULL,
    epoch           INTEGER NOT NULL CHECK (epoch >= 1),
    state           TEXT NOT NULL CHECK (state IN ('fenced', 'succeeded', 'failed', 'unknown', 'reconciled')),
    request_hash    TEXT NOT NULL,
    response_ref    TEXT,
    usage_json      TEXT,
    error_code      TEXT,
    fenced_at       TEXT NOT NULL,
    settled_at      TEXT
) STRICT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_step_no
    ON agt_attempts (turn_id, step, attempt_no);

-- At most one active/unknown outbound attempt per (turn_id, step)
CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_active_step
    ON agt_attempts (turn_id, step)
    WHERE state IN ('fenced', 'unknown');

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_publish_key
    ON agt_attempts (idem_key)
    WHERE kind = 'publish';

-- Append-only first-verify profile pin for legacy-2026-09-untagged records (D04)
CREATE TABLE IF NOT EXISTS agt_hash_verifications (
    record_ref       TEXT PRIMARY KEY,
    verified_profile TEXT NOT NULL CHECK (verified_profile IN ('rfc8785-v1', 'legacy-2026-09-escaped')),
    verified_at      TEXT NOT NULL
) STRICT;
