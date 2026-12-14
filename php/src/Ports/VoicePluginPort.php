<?php

declare(strict_types=1);

namespace AgenTools\Ports;

/**
 * Universal AgenTools Voice Plugin Port (`voice/1`) — implemented by the Loqum OCI adapter
 * in both neutral bots and Edufy AiCore (S04 §1, D15-D17). Zero school-specific fields.
 */
interface VoicePluginPort
{
    /** GET /v1/capabilities — fetch capabilities & pin `capabilities_digest` at session creation. */
    public function capabilities(): array;

    /**
     * POST /v1/sessions (idempotent on project_id_from_jwt + session_ref).
     * On lost response, call `findSessionByRef()` before retrying!
     */
    public function openSession(array $request): array;

    /** GET /v1/sessions/by-ref/{session_ref} — returns active AND closed sessions + request_digest. */
    public function findSessionByRef(string $sessionRef): ?array;

    /** PUT /v1/sessions/{id}/voice/utterances/{input_key} — open voice_memo or live_stream (open_digest excludes audio_evidence). */
    public function openUtterance(string $sessionId, string $inputKey, array $request): array;

    /** POST /v1/sessions/{id}/voice/utterances/{input_key}/finalize — returns UtteranceView with segments[], segments_digest, hash_profile. */
    public function finalizeUtterance(string $sessionId, string $inputKey, array $request): array;

    /**
     * POST /v1/sessions/{id}/voice/speak — idempotent on (session_id, binding_key, speak_key).
     * Carries opaque `host_generation_ref`, echoed by Loqum on every playout/receipt/interrupt/revoke event.
     */
    public function speak(string $sessionId, array $request): array;

    /** GET /v1/sessions/{id}/voice/speak/{speak_key} — recover lost speak response without duplicate TTS. */
    public function findSpeak(string $sessionId, string $speakKey): ?array;

    /** POST /v1/sessions/{id}/voice/interrupt — revokes interactive commands (seq < interrupt_ack) and halts audio. */
    public function interrupt(string $sessionId, array $request): array;

    /**
     * POST /v1/sessions/{id}/voice/interactive/ack — mandatory host-authenticated proxy path
     * (LiveKit tokens enforce `can_publish_data=False`). Returns 409 command_revoked if revoked on server.
     */
    public function acknowledgeInteractiveCommand(string $sessionId, array $request): array;

    /** GET /v1/sessions/{id}/events?after_seq=... — returns ordered events or compacted snapshot + tombstones. */
    public function pullEvents(string $sessionId, int $afterSeq): array;

    /** POST /v1/sessions/{id}/close — closes transport room only (does NOT prove zero usage!). */
    public function closeSession(string $sessionId, string $reason): array;

    /** GET /v1/sessions/{id}/usage?attempt=... — decoupled provisional/final UsageReceipt + delta adjustments. */
    public function readUsageReceipt(string $sessionId, string $attemptRef): ?array;
}
