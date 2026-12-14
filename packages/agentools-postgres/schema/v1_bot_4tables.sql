-- AgenTools Minimal 4-Table Bot Schema (PostgreSQL 18/19)
-- When HistorySource is external (e.g. Chatom), agt_conversations & agt_messages are omitted;
-- host installs only agt_turns, agt_attempts, and agt_hash_verifications.
-- Claiming uses SELECT ... FOR UPDATE SKIP LOCKED + atomic epoch bump.

CREATE TABLE IF NOT EXISTS agt_conversations (
    id              TEXT PRIMARY KEY,
    tenant_id       TEXT NOT NULL,
    bot_id          TEXT NOT NULL,
    bot_revision    INTEGER NOT NULL CHECK (bot_revision >= 1),
    external_ref    TEXT,
    policy_version  TEXT NOT NULL,
    status          TEXT NOT NULL CHECK (status IN ('active', 'closed', 'archived')),
    next_seq        BIGINT NOT NULL DEFAULT 1 CHECK (next_seq >= 1),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_conversations_external
    ON agt_conversations (tenant_id, bot_id, external_ref)
    WHERE external_ref IS NOT NULL;

CREATE TABLE IF NOT EXISTS agt_turns (
    id               TEXT PRIMARY KEY,
    seq              BIGINT GENERATED ALWAYS AS IDENTITY,
    bot_id           TEXT NOT NULL,
    bot_revision     INTEGER NOT NULL CHECK (bot_revision >= 1),
    conversation_key TEXT NOT NULL,
    trigger_key      TEXT NOT NULL,
    ordinal          BIGINT NOT NULL CHECK (ordinal >= 1),
    state            TEXT NOT NULL CHECK (state IN (
                         'queued', 'running', 'suspended_approval', 'suspended_budget',
                         'suspended_reconciliation', 'publishing', 'completed', 'failed', 'cancelled'
                     )),
    version          BIGINT NOT NULL DEFAULT 1 CHECK (version >= 1),
    epoch            BIGINT NOT NULL DEFAULT 1 CHECK (epoch >= 1),
    lease_until      TIMESTAMPTZ,
    canon_profile    TEXT NOT NULL DEFAULT 'rfc8785-v1' CHECK (canon_profile IN ('rfc8785-v1', 'legacy-2026-09-untagged')),
    policy_hash      TEXT NOT NULL,
    history_cursor   BIGINT NOT NULL CHECK (history_cursor >= 0),
    delivery_id      TEXT NOT NULL,
    published_ref    TEXT,
    result_hash      TEXT,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_trigger
    ON agt_turns (bot_id, conversation_key, trigger_key);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_delivery
    ON agt_turns (delivery_id);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_turns_active_serial
    ON agt_turns (bot_id, conversation_key)
    WHERE state IN ('running', 'publishing');

CREATE TABLE IF NOT EXISTS agt_messages (
    id              TEXT PRIMARY KEY,
    conversation_id TEXT NOT NULL REFERENCES agt_conversations(id) ON DELETE RESTRICT,
    seq             BIGINT NOT NULL CHECK (seq >= 1),
    role            TEXT NOT NULL CHECK (role IN ('user', 'assistant', 'system', 'tool')),
    body_ref        TEXT NOT NULL,
    source_key      TEXT,
    turn_id         TEXT REFERENCES agt_turns(id) ON DELETE RESTRICT,
    visibility      TEXT NOT NULL DEFAULT 'visible' CHECK (visibility IN ('visible', 'hidden', 'redacted')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_seq
    ON agt_messages (conversation_id, seq);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_source_key
    ON agt_messages (conversation_id, source_key)
    WHERE source_key IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_messages_assistant_turn
    ON agt_messages (turn_id)
    WHERE role = 'assistant' AND turn_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS agt_attempts (
    id              TEXT PRIMARY KEY,
    turn_id         TEXT NOT NULL REFERENCES agt_turns(id) ON DELETE RESTRICT,
    step            INTEGER NOT NULL CHECK (step >= 1),
    attempt_no      INTEGER NOT NULL CHECK (attempt_no >= 1),
    kind            TEXT NOT NULL CHECK (kind IN ('model', 'tool', 'publish')),
    idem_class      TEXT NOT NULL CHECK (idem_class IN ('read_only', 'keyed', 'non_idempotent')),
    idem_key        TEXT NOT NULL,
    epoch           BIGINT NOT NULL CHECK (epoch >= 1),
    state           TEXT NOT NULL CHECK (state IN ('fenced', 'succeeded', 'failed', 'unknown', 'reconciled')),
    request_hash    TEXT NOT NULL,
    response_ref    TEXT,
    usage_json      JSONB,
    error_code      TEXT,
    fenced_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    settled_at      TIMESTAMPTZ
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_step_no
    ON agt_attempts (turn_id, step, attempt_no);

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_active_step
    ON agt_attempts (turn_id, step)
    WHERE state IN ('fenced', 'unknown');

CREATE UNIQUE INDEX IF NOT EXISTS uq_agt_attempts_publish_key
    ON agt_attempts (idem_key)
    WHERE kind = 'publish';

CREATE TABLE IF NOT EXISTS agt_hash_verifications (
    record_ref       TEXT PRIMARY KEY,
    verified_profile TEXT NOT NULL CHECK (verified_profile IN ('rfc8785-v1', 'legacy-2026-09-escaped')),
    verified_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Upgrade pre-profile turns without tagging historical bytes as RFC 8785.
DO $$
DECLARE
    cutover_seq BIGINT;
BEGIN
    ALTER TABLE agt_turns ADD COLUMN IF NOT EXISTS canon_profile TEXT;
    UPDATE agt_turns SET canon_profile = 'legacy-2026-09-untagged' WHERE canon_profile IS NULL;
    ALTER TABLE agt_turns
        ALTER COLUMN canon_profile SET DEFAULT 'rfc8785-v1',
        ALTER COLUMN canon_profile SET NOT NULL,
        DROP CONSTRAINT IF EXISTS agt_turns_canon_profile_check;
    ALTER TABLE agt_turns ADD CONSTRAINT agt_turns_canon_profile_check
        CHECK (canon_profile IN ('rfc8785-v1', 'legacy-2026-09-untagged'));

    -- Freeze the boundary once, including zero on a fresh install.
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'agt_turns'::regclass
          AND conname = 'agt_turns_canon_profile_cutover_check'
    ) THEN
        SELECT COALESCE(MAX(seq), 0) INTO cutover_seq
        FROM agt_turns WHERE canon_profile = 'legacy-2026-09-untagged';

        EXECUTE format(
            'ALTER TABLE agt_turns ADD CONSTRAINT agt_turns_canon_profile_cutover_check '
            'CHECK (canon_profile <> ''legacy-2026-09-untagged'' OR seq <= %s)',
            cutover_seq
        );
    END IF;
END;
$$;
