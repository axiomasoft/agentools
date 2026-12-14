#!/usr/bin/env python3
"""Deterministic loopback HTTP fake-gateway for Loqum voice/1 (S04 §1, P1.3).

Implements all 12 voice/1 endpoints with strict Draft 2020-12 JSON Schema
validation against the frozen `voice-v1-contract.schema.json`, RFC 8785 JCS
digests, NFC utterance normalization, fault-injection for lost session
responses, interactive command revocation ordering, and compacted event
snapshots with tombstones. Zero Docker or LiveKit dependencies.
"""

from __future__ import annotations

import argparse
import hashlib
import http.server
import json
import re
import socketserver
import sys
import threading
import unicodedata
import urllib.parse
from typing import Any

from jsonschema import Draft202012Validator, ValidationError

# Frozen verbatim from examples/schemas/voice-v1-contract.schema.json
VOICE_V1_CONTRACT_SCHEMA: dict[str, Any] = {
    "$schema": "https://json-schema.org/draft/2020-12/schema",
    "$id": "https://axiomasoft.dev/schemas/loqum/voice-v1-contract.schema.json",
    "title": "Loqum Universal OCI Plugin Contract voice/1",
    "description": (
        "Canonical request/response/event definitions for voice/1 (D15-D17). "
        "Zero school-specific fields. Portable regex subset only."
    ),
    "$defs": {
        "Identifier": {
            "type": "string",
            "minLength": 1,
            "maxLength": 256,
        },
        "Sha256Digest": {
            "type": "string",
            "pattern": "^sha-256:[0-9a-f]{64}$",
        },
        "CapabilitiesResponse": {
            "type": "object",
            "additionalProperties": False,
            "required": [
                "contract",
                "capabilities_digest",
                "gateway_version",
                "features",
                "closure_reasons",
            ],
            "properties": {
                "contract": {"const": "voice-capabilities/1"},
                "capabilities_digest": {"$ref": "#/$defs/Sha256Digest"},
                "gateway_version": {"type": "string", "minLength": 1, "maxLength": 64},
                "features": {
                    "type": "object",
                    "additionalProperties": False,
                    "required": [
                        "dictation",
                        "live_audio",
                        "playout_receipts",
                        "interactive_ack",
                        "recording",
                        "usage_receipt",
                    ],
                    "properties": {
                        "dictation": {
                            "type": "string",
                            "enum": ["ready", "degraded", "disabled"],
                        },
                        "live_audio": {
                            "type": "string",
                            "enum": ["ready", "degraded", "disabled"],
                        },
                        "playout_receipts": {
                            "type": "string",
                            "enum": ["ready", "degraded", "disabled"],
                        },
                        "interactive_ack": {
                            "type": "string",
                            "enum": ["ready", "degraded", "disabled"],
                        },
                        "recording": {
                            "type": "string",
                            "enum": ["ready", "degraded", "disabled"],
                        },
                        "usage_receipt": {
                            "type": "string",
                            "enum": ["ready", "degraded", "disabled"],
                        },
                    },
                },
                "closure_reasons": {
                    "type": "array",
                    "minItems": 1,
                    "uniqueItems": True,
                    "items": {
                        "type": "string",
                        "pattern": "^[a-z][a-z0-9_]{1,63}$",
                    },
                },
            },
        },
        "AudioEvidence": {
            "oneOf": [
                {
                    "type": "object",
                    "additionalProperties": False,
                    "required": ["kind", "ref", "sha256"],
                    "properties": {
                        "kind": {"const": "artifact_sha256"},
                        "ref": {"$ref": "#/$defs/Identifier"},
                        "sha256": {"$ref": "#/$defs/Sha256Digest"},
                    },
                },
                {
                    "type": "object",
                    "additionalProperties": False,
                    "required": ["kind", "reason"],
                    "properties": {
                        "kind": {"const": "not_retained"},
                        "reason": {
                            "type": "string",
                            "enum": ["no_recording_consent", "policy"],
                        },
                    },
                },
            ]
        },
        "UtteranceOpenRequest": {
            "type": "object",
            "additionalProperties": False,
            "required": [
                "mode",
                "binding_key",
                "media_epoch",
                "auth_revision",
                "context_revision",
                "open_deadline_at",
            ],
            "properties": {
                "mode": {"type": "string", "enum": ["voice_memo", "live_stream"]},
                "binding_key": {"$ref": "#/$defs/Identifier"},
                "participant_track": {"type": ["string", "null"], "maxLength": 128},
                "media_epoch": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 9007199254740991,
                },
                "auth_revision": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 9007199254740991,
                },
                "context_revision": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 9007199254740991,
                },
                "open_deadline_at": {
                    "type": "string",
                    "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$",
                },
                "audio_evidence": {
                    "oneOf": [{"type": "null"}, {"$ref": "#/$defs/AudioEvidence"}]
                },
            },
        },
        "UtteranceSegment": {
            "type": "object",
            "additionalProperties": False,
            "required": ["segment_id", "position", "text", "start_ms", "end_ms"],
            "properties": {
                "segment_id": {"$ref": "#/$defs/Identifier"},
                "position": {"type": "integer", "minimum": 0, "maximum": 255},
                "text": {"type": "string", "minLength": 1, "maxLength": 4096},
                "start_ms": {"type": "integer", "minimum": 0, "maximum": 3600000},
                "end_ms": {"type": "integer", "minimum": 1, "maximum": 3600000},
            },
        },
        "UtteranceFinalizeRequest": {
            "type": "object",
            "additionalProperties": False,
            "required": [
                "media_epoch",
                "auth_revision",
                "context_revision",
                "audio_evidence",
                "segments",
            ],
            "properties": {
                "media_epoch": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 9007199254740991,
                },
                "auth_revision": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 9007199254740991,
                },
                "context_revision": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 9007199254740991,
                },
                "audio_evidence": {"$ref": "#/$defs/AudioEvidence"},
                "segments": {
                    "type": "array",
                    "minItems": 1,
                    "maxItems": 256,
                    "items": {"$ref": "#/$defs/UtteranceSegment"},
                },
            },
        },
        "SpeakRequest": {
            "type": "object",
            "additionalProperties": False,
            "required": [
                "binding_key",
                "speak_key",
                "host_generation_ref",
                "media_epoch",
                "response_ref",
                "response_version",
                "response_hash",
                "display_text",
                "spoken_text",
            ],
            "properties": {
                "binding_key": {"$ref": "#/$defs/Identifier"},
                "speak_key": {"$ref": "#/$defs/Identifier"},
                "host_generation_ref": {"$ref": "#/$defs/Identifier"},
                "media_epoch": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 9007199254740991,
                },
                "response_ref": {"$ref": "#/$defs/Identifier"},
                "response_version": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 9007199254740991,
                },
                "response_hash": {"$ref": "#/$defs/Sha256Digest"},
                "display_text": {"type": "string", "minLength": 1, "maxLength": 65536},
                "spoken_text": {"type": "string", "minLength": 1, "maxLength": 65536},
                "word_timing_map_ref": {"type": ["string", "null"], "maxLength": 256},
            },
        },
        "InteractiveAckRequest": {
            "type": "object",
            "additionalProperties": False,
            "required": [
                "command_id",
                "command_revision",
                "generation_epoch",
                "observed_through_seq",
                "ack_key",
                "participant_identity",
                "status",
            ],
            "properties": {
                "command_id": {"$ref": "#/$defs/Identifier"},
                "command_revision": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 9007199254740991,
                },
                "generation_epoch": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 9007199254740991,
                },
                "observed_through_seq": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 9007199254740991,
                },
                "ack_key": {"$ref": "#/$defs/Identifier"},
                "participant_identity": {"$ref": "#/$defs/Identifier"},
                "status": {
                    "type": "string",
                    "enum": ["applied", "skipped", "expired", "revoked_locally"],
                },
            },
        },
        "UsageReceipt": {
            "type": "object",
            "additionalProperties": False,
            "required": [
                "receipt_id",
                "attempt_ref",
                "status",
                "revision",
                "audio_input_ms",
                "audio_output_ms",
                "stt_chars",
                "tts_chars",
            ],
            "properties": {
                "receipt_id": {"$ref": "#/$defs/Identifier"},
                "attempt_ref": {"$ref": "#/$defs/Identifier"},
                "status": {"type": "string", "enum": ["provisional", "final"]},
                "revision": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 9007199254740991,
                },
                "adjusts_receipt_id": {"type": ["string", "null"], "maxLength": 256},
                "audio_input_ms": {"type": "integer", "minimum": 0, "maximum": 86400000},
                "audio_output_ms": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 86400000,
                },
                "stt_chars": {"type": "integer", "minimum": 0, "maximum": 10000000},
                "tts_chars": {"type": "integer", "minimum": 0, "maximum": 10000000},
            },
        },
    },
}

FORBIDDEN_PRODUCT_KEYS = frozenset(
    {
        "school_id",
        "school_uuid",
        "grade",
        "class_id",
        "student_id",
        "teacher_id",
        "parent_id",
    }
)

SHA256_RE = re.compile(r"^sha-256:[0-9a-f]{64}$")


def jcs_canonicalize(value: Any) -> str:
    """RFC 8785 JCS serialization for JSON objects/arrays/strings/ints/bools/null."""
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


def sha256_jcs(value: Any) -> str:
    canon = jcs_canonicalize(value)
    return "sha-256:" + hashlib.sha256(canon.encode("utf-8")).hexdigest()


def _build_validators() -> dict[str, Draft202012Validator]:
    validators: dict[str, Draft202012Validator] = {}
    for name in (
        "CapabilitiesResponse",
        "UtteranceOpenRequest",
        "UtteranceFinalizeRequest",
        "SpeakRequest",
        "InteractiveAckRequest",
        "UsageReceipt",
    ):
        subschema = {
            "$schema": VOICE_V1_CONTRACT_SCHEMA["$schema"],
            "$defs": VOICE_V1_CONTRACT_SCHEMA["$defs"],
            "$ref": f"#/$defs/{name}",
        }
        validators[name] = Draft202012Validator(subschema)
    return validators


VALIDATORS = _build_validators()


def validate_contract(definition: str, payload: Any) -> None:
    try:
        VALIDATORS[definition].validate(payload)
    except ValidationError as exc:
        raise ValueError(f"schema violation ({definition}): {exc.message}") from exc


def find_forbidden_product_key(value: Any) -> str | None:
    if isinstance(value, dict):
        for k, v in value.items():
            if k in FORBIDDEN_PRODUCT_KEYS:
                return str(k)
            nested = find_forbidden_product_key(v)
            if nested is not None:
                return nested
    elif isinstance(value, list):
        for item in value:
            nested = find_forbidden_product_key(item)
            if nested is not None:
                return nested
    return None


def derive_project_id_from_jwt(token: str) -> str:
    """Derive project_id strictly from the authenticated bearer credential."""
    if token.startswith("proj:"):
        parts = token.split(":", 2)
        if len(parts) >= 2 and parts[1]:
            return parts[1]
    return "proj_default"


class GatewayState:
    """Thread-safe deterministic state machine for all 12 voice/1 routes."""

    def __init__(self, drop_session_response_once: set[str] | None = None) -> None:
        self._lock = threading.Lock()
        self._drop_once: set[str] = set(drop_session_response_once or ())
        self._dropped_already: set[str] = set()

        features = {
            "dictation": "ready",
            "live_audio": "ready",
            "playout_receipts": "ready",
            "interactive_ack": "ready",
            "recording": "disabled",
            "usage_receipt": "ready",
        }
        closure_reasons = [
            "source_revoked",
            "response_superseded",
            "session_closed",
            "consent_withdrawn",
            "media_reset",
            "stream_timeout",
            "reaped",
            "superseded",
        ]
        self.capabilities_digest = sha256_jcs(
            {
                "contract": "voice-capabilities/1",
                "gateway_version": "1.0.0-fake",
                "features": features,
                "closure_reasons": closure_reasons,
            }
        )
        self.capabilities_payload: dict[str, Any] = {
            "contract": "voice-capabilities/1",
            "capabilities_digest": self.capabilities_digest,
            "gateway_version": "1.0.0-fake",
            "features": features,
            "closure_reasons": closure_reasons,
        }
        validate_contract("CapabilitiesResponse", self.capabilities_payload)

        # Sessions indexed by session_id and by (project_id, session_ref)
        self.sessions: dict[str, dict[str, Any]] = {}
        self.sessions_by_ref: dict[tuple[str, str], str] = {}
        self.rooms_created: int = 0

    def handle_capabilities(self) -> tuple[int, dict[str, Any]]:
        return 200, dict(self.capabilities_payload)

    def handle_create_session(
        self, project_id: str, body: Any
    ) -> tuple[int, dict[str, Any], bool]:
        if not isinstance(body, dict):
            return 400, {"error": "invalid_session_request"}, False
        forbidden = find_forbidden_product_key(body)
        if forbidden is not None:
            return 400, {"error": "forbidden_product_field", "field": forbidden}, False
        host = body.get("host")
        session_ref = host.get("session_ref") if isinstance(host, dict) else None
        host_digest = body.get("host_capabilities_digest")
        if (
            not isinstance(session_ref, str)
            or not session_ref
            or len(session_ref) > 256
            or not isinstance(host_digest, str)
            or not SHA256_RE.match(host_digest)
        ):
            return 400, {"error": "invalid_session_request"}, False

        if host_digest != self.capabilities_digest:
            return (
                409,
                {
                    "error": "capabilities_digest_mismatch",
                    "expected": self.capabilities_digest,
                },
                False,
            )

        request_digest = sha256_jcs(body)
        key = (project_id, session_ref)

        with self._lock:
            existing_id = self.sessions_by_ref.get(key)
            if existing_id is not None:
                existing = self.sessions[existing_id]
                if existing["request_digest"] != request_digest:
                    return 409, {"error": "session_conflict"}, False
                return 200, self._session_view(existing), False

            self.rooms_created += 1
            session_id = f"sess_{self.rooms_created}_{re.sub(r'[^a-zA-Z0-9_-]', '_', session_ref)}"
            session: dict[str, Any] = {
                "session_id": session_id,
                "project_id": project_id,
                "session_ref": session_ref,
                "status": "open",
                "close_reason": None,
                "media_epoch": 1,
                "generation_epoch": 0,
                "capabilities_digest": self.capabilities_digest,
                "request_digest": request_digest,
                "rooms_created": self.rooms_created,
                "utterances": {},
                "speaks": {},
                "commands": {},
                "events": [],
                "next_seq": 10,
                "usage": {
                    "audio_input_ms": 0,
                    "audio_output_ms": 0,
                    "stt_chars": 0,
                    "tts_chars": 0,
                },
            }
            self.sessions[session_id] = session
            self.sessions_by_ref[key] = session_id

            should_drop = (
                session_ref in self._drop_once
                and session_ref not in self._dropped_already
            )
            if should_drop:
                self._dropped_already.add(session_ref)
            return 200, self._session_view(session), should_drop

    def handle_find_session_by_ref(
        self, project_id: str, session_ref: str, query_project_id: str | None
    ) -> tuple[int, dict[str, Any]]:
        # IDOR protection: query project_id is only allowed as equality assertion with JWT.
        if query_project_id is not None and query_project_id != project_id:
            return 403, {"error": "project_id_mismatch"}

        with self._lock:
            session_id = self.sessions_by_ref.get((project_id, session_ref))
            if session_id is None:
                return 404, {"error": "session_not_found"}
            # Returns closed sessions too (never 404 for closed sessions!)
            return 200, self._session_view(self.sessions[session_id])

    def handle_open_utterance(
        self, project_id: str, session_id: str, input_key: str, body: Any
    ) -> tuple[int, dict[str, Any]]:
        forbidden = find_forbidden_product_key(body)
        if forbidden is not None:
            return 400, {"error": "forbidden_product_field", "field": forbidden}
        try:
            validate_contract("UtteranceOpenRequest", body)
        except ValueError as exc:
            return 400, {"error": "validation_error", "detail": str(exc)}

        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}

            mode = body["mode"]
            binding_key = body["binding_key"]
            media_epoch = body["media_epoch"]
            participant_track = body.get("participant_track")
            # S04 §1.1: open_digest = H(session_id, input_key, binding_key, mode, media_epoch)
            # Explicitly excludes audio_evidence!
            open_digest = sha256_jcs(
                [session_id, input_key, binding_key, mode, media_epoch]
            )

            existing = session["utterances"].get(input_key)
            if existing is not None:
                if existing["mode"] != mode:
                    return 409, {"error": "mode_conflict"}
                if existing["state"] == "finalized":
                    # Repeat PUT after finalize returns 200 with finalized UtteranceView (never reopens, never 409!)
                    return 200, dict(existing)
                if existing["open_digest"] != open_digest:
                    return 409, {"error": "utterance_conflict"}
                return 200, dict(existing)

            # Enforce at most 1 open live_stream per (session, participant_track)
            if mode == "live_stream":
                for other in session["utterances"].values():
                    if (
                        other["mode"] == "live_stream"
                        and other["state"] == "open"
                        and other.get("participant_track") == participant_track
                    ):
                        other["state"] = "closed"
                        other["close_reason"] = "superseded"

            utterance = {
                "session_id": session_id,
                "input_key": input_key,
                "mode": mode,
                "binding_key": binding_key,
                "participant_track": participant_track,
                "media_epoch": media_epoch,
                "open_digest": open_digest,
                "state": "open",
                "audio_evidence": body.get("audio_evidence"),
                "segments": [],
                "text": "",
                "segments_digest": None,
                "hash_profile": "rfc8785-v1",
            }
            session["utterances"][input_key] = utterance
            return 200, dict(utterance)

    def handle_finalize_utterance(
        self, project_id: str, session_id: str, input_key: str, body: Any
    ) -> tuple[int, dict[str, Any]]:
        forbidden = find_forbidden_product_key(body)
        if forbidden is not None:
            return 400, {"error": "forbidden_product_field", "field": forbidden}
        try:
            validate_contract("UtteranceFinalizeRequest", body)
        except ValueError as exc:
            return 400, {"error": "validation_error", "detail": str(exc)}

        segments = body["segments"]
        normalized_segments: list[dict[str, Any]] = []
        triples: list[list[Any]] = []
        texts: list[str] = []
        audio_input_ms = 0
        for idx, seg in enumerate(segments):
            if seg["position"] != idx:
                return 400, {"error": "non_dense_segment_positions"}
            nfc_text = unicodedata.normalize("NFC", seg["text"])
            norm_seg = dict(seg)
            norm_seg["text"] = nfc_text
            normalized_segments.append(norm_seg)
            triples.append([seg["segment_id"], idx, nfc_text])
            texts.append(nfc_text)
            audio_input_ms = max(audio_input_ms, int(seg["end_ms"]))

        joined_text = " ".join(texts)
        segments_canon = jcs_canonicalize(triples)
        segments_digest = (
            "sha-256:" + hashlib.sha256(segments_canon.encode("utf-8")).hexdigest()
        )
        finalize_digest = sha256_jcs(
            {
                "audio_evidence": body["audio_evidence"],
                "segments_digest": segments_digest,
                "media_epoch": body["media_epoch"],
            }
        )

        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}

            utterance = session["utterances"].get(input_key)
            if utterance is None:
                return 404, {"error": "utterance_not_found"}
            if utterance["state"] == "closed":
                return 409, {"error": "utterance_closed"}
            if utterance["state"] == "finalized":
                if utterance.get("finalize_digest") != finalize_digest:
                    return 409, {"error": "finalize_conflict"}
                return 200, dict(utterance)

            utterance["state"] = "finalized"
            utterance["audio_evidence"] = body["audio_evidence"]
            utterance["segments"] = normalized_segments
            utterance["text"] = joined_text
            utterance["segments_canon"] = segments_canon
            utterance["segments_digest"] = segments_digest
            utterance["hash_profile"] = "rfc8785-v1"
            utterance["finalize_digest"] = finalize_digest

            session["usage"]["audio_input_ms"] += audio_input_ms
            session["usage"]["stt_chars"] += len(joined_text)
            return 200, dict(utterance)

    def handle_speak(
        self, project_id: str, session_id: str, body: Any
    ) -> tuple[int, dict[str, Any]]:
        forbidden = find_forbidden_product_key(body)
        if forbidden is not None:
            return 400, {"error": "forbidden_product_field", "field": forbidden}
        try:
            validate_contract("SpeakRequest", body)
        except ValueError as exc:
            return 400, {"error": "validation_error", "detail": str(exc)}

        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}
            if body["media_epoch"] != session["media_epoch"]:
                return 409, {"error": "stale_media_epoch"}

            speak_key = body["speak_key"]
            binding_key = body["binding_key"]
            existing = session["speaks"].get((binding_key, speak_key))
            if existing is not None:
                if existing["response_hash"] != body["response_hash"]:
                    return 409, {"error": "speak_conflict"}
                return 200, dict(existing)

            session["generation_epoch"] += 1
            gen_epoch = session["generation_epoch"]
            command_id = f"cmd_{speak_key}"
            session["commands"][command_id] = {
                "command_id": command_id,
                "command_revision": 1,
                "generation_epoch": gen_epoch,
                "status": "active",
                "revoked_at_seq": None,
            }

            speak_view = {
                "session_id": session_id,
                "binding_key": binding_key,
                "speak_key": speak_key,
                "host_generation_ref": body["host_generation_ref"],
                "generation_epoch": gen_epoch,
                "media_epoch": body["media_epoch"],
                "response_ref": body["response_ref"],
                "response_version": body["response_version"],
                "response_hash": body["response_hash"],
                "display_text": body["display_text"],
                "spoken_text": body["spoken_text"],
                "interactive_commands": [
                    {
                        "command_id": command_id,
                        "command_revision": 1,
                        "generation_epoch": gen_epoch,
                    }
                ],
            }
            session["speaks"][(binding_key, speak_key)] = speak_view
            session["usage"]["tts_chars"] += len(body["spoken_text"])
            return 200, dict(speak_view)

    def handle_find_speak(
        self, project_id: str, session_id: str, speak_key: str
    ) -> tuple[int, dict[str, Any]]:
        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}
            for (_binding, sk), view in session["speaks"].items():
                if sk == speak_key:
                    return 200, dict(view)
            return 404, {"error": "speak_not_found"}

    def handle_interrupt(
        self, project_id: str, session_id: str, body: Any
    ) -> tuple[int, dict[str, Any]]:
        if not isinstance(body, dict):
            return 400, {"error": "invalid_interrupt_request"}
        forbidden = find_forbidden_product_key(body)
        if forbidden is not None:
            return 400, {"error": "forbidden_product_field", "field": forbidden}

        gen_epoch = body.get("generation_epoch")
        media_epoch = body.get("media_epoch")
        reason = body.get("reason")
        interrupted_at_ms = body.get("interrupted_at_ms", 0)
        if (
            not isinstance(gen_epoch, int)
            or gen_epoch < 1
            or not isinstance(media_epoch, int)
            or media_epoch < 1
            or not isinstance(reason, str)
            or not reason
        ):
            return 400, {"error": "invalid_interrupt_request"}

        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}

            host_generation_ref = None
            for view in session["speaks"].values():
                if view["generation_epoch"] == gen_epoch:
                    host_generation_ref = view["host_generation_ref"]
                    break

            emitted: list[dict[str, Any]] = []
            revoke_events: list[dict[str, Any]] = []
            # Emit interactive.revoke strictly BEFORE interrupt_ack (revoke.seq < interrupt_ack.seq)
            for cmd in session["commands"].values():
                if (
                    cmd["generation_epoch"] == gen_epoch
                    and cmd["status"] == "active"
                ):
                    seq = session["next_seq"]
                    session["next_seq"] += 1
                    cmd["status"] = "revoked"
                    cmd["revoked_at_seq"] = seq
                    ev = {
                        "seq": seq,
                        "type": "interactive.revoke",
                        "command_id": cmd["command_id"],
                        "command_revision": cmd["command_revision"],
                        "generation_epoch": gen_epoch,
                        "host_generation_ref": host_generation_ref,
                        "closure_reason": "response_superseded",
                    }
                    session["events"].append(ev)
                    emitted.append(ev)
                    revoke_events.append(ev)

            ack_seq = session["next_seq"]
            session["next_seq"] += 1
            ack_event = {
                "seq": ack_seq,
                "type": "interrupt_ack",
                "generation_epoch": gen_epoch,
                "host_generation_ref": host_generation_ref,
                "media_epoch": media_epoch,
                "reason": reason,
                "interrupted_at_ms": interrupted_at_ms,
            }
            session["events"].append(ack_event)
            emitted.append(ack_event)
            if isinstance(interrupted_at_ms, int) and interrupted_at_ms > 0:
                session["usage"]["audio_output_ms"] += interrupted_at_ms

            return (
                200,
                {
                    "session_id": session_id,
                    "generation_epoch": gen_epoch,
                    "host_generation_ref": host_generation_ref,
                    "media_epoch": media_epoch,
                    "interrupted_at_ms": interrupted_at_ms,
                    "revoke_events": revoke_events,
                    "interrupt_ack_seq": ack_seq,
                    "events": emitted,
                },
            )

    def handle_interactive_ack(
        self, project_id: str, session_id: str, body: Any
    ) -> tuple[int, dict[str, Any]]:
        forbidden = find_forbidden_product_key(body)
        if forbidden is not None:
            return 400, {"error": "forbidden_product_field", "field": forbidden}
        try:
            validate_contract("InteractiveAckRequest", body)
        except ValueError as exc:
            return 400, {"error": "validation_error", "detail": str(exc)}

        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}

            cmd_id = body["command_id"]
            cmd = session["commands"].get(cmd_id)
            # Server is sole arbiter: revoked command ALWAYS returns 409 command_revoked
            if cmd is not None and cmd["status"] == "revoked":
                return (
                    409,
                    {
                        "error": "command_revoked",
                        "command_id": cmd_id,
                        "revoked_at_seq": cmd["revoked_at_seq"],
                    },
                )

            seq = session["next_seq"]
            session["next_seq"] += 1
            return (
                200,
                {
                    "status": "accepted",
                    "command_id": cmd_id,
                    "ack_key": body["ack_key"],
                    "event_seq": seq,
                },
            )

    def handle_pull_events(
        self, project_id: str, session_id: str, after_seq: int
    ) -> tuple[int, dict[str, Any]]:
        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}

            # S-V4 golden compacted snapshot scenario:
            # Cursor 41 was compacted through snapshot_seq=48 with tombstone for event 42.
            if after_seq == 41:
                return (
                    200,
                    {
                        "kind": "snapshot",
                        "snapshot_seq": 48,
                        "active_commands": [
                            {
                                "command_id": "cmd_active_47",
                                "command_revision": 1,
                                "generation_epoch": 2,
                                "status": "active",
                            }
                        ],
                        "tombstones": [
                            {
                                "command_id": "cmd_42",
                                "command_revision": 1,
                                "revoked_at_seq": 42,
                                "closure_reason": "response_superseded",
                            },
                            {
                                "command_id": "cmd_future_46",
                                "command_revision": 1,
                                "revoked_at_seq": 46,
                                "closure_reason": "future_vendor_reason",
                            },
                        ],
                        "events": [
                            {
                                "seq": 49,
                                "type": "playout.progress",
                                "generation_epoch": 2,
                                "host_generation_ref": "gen_ref_2",
                                "media_epoch": 1,
                            }
                        ],
                    },
                )

            if after_seq == 48:
                return (
                    200,
                    {
                        "kind": "events",
                        "events": [
                            {
                                "seq": 49,
                                "type": "playout.progress",
                                "generation_epoch": 2,
                                "host_generation_ref": "gen_ref_2",
                                "media_epoch": 1,
                            }
                        ],
                    },
                )

            matching = [ev for ev in session["events"] if ev["seq"] > after_seq]
            return 200, {"kind": "events", "events": matching}

    def handle_close_session(
        self, project_id: str, session_id: str, body: Any
    ) -> tuple[int, dict[str, Any]]:
        reason = "session_closed"
        if isinstance(body, dict) and isinstance(body.get("reason"), str) and body["reason"]:
            reason = body["reason"]

        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}
            session["status"] = "closed"
            session["close_reason"] = reason
            return 200, self._session_view(session)

    def handle_usage(
        self, project_id: str, session_id: str, attempt_ref: str
    ) -> tuple[int, dict[str, Any]]:
        if not attempt_ref:
            return 400, {"error": "missing_attempt_ref"}

        with self._lock:
            session = self._get_session_locked(project_id, session_id)
            if session is None:
                return 404, {"error": "session_not_found"}
            usage = session["usage"]
            receipt = {
                "receipt_id": f"rcpt_{session_id}_{attempt_ref}",
                "attempt_ref": attempt_ref,
                "status": "final" if session["status"] == "closed" else "provisional",
                "revision": 1,
                "audio_input_ms": int(usage["audio_input_ms"]),
                "audio_output_ms": int(usage["audio_output_ms"]),
                "stt_chars": int(usage["stt_chars"]),
                "tts_chars": int(usage["tts_chars"]),
            }
            validate_contract("UsageReceipt", receipt)
            return 200, receipt

    def _get_session_locked(
        self, project_id: str, session_id: str
    ) -> dict[str, Any] | None:
        session = self.sessions.get(session_id)
        if session is None or session["project_id"] != project_id:
            return None
        return session

    def _session_view(self, session: dict[str, Any]) -> dict[str, Any]:
        return {
            "session_id": session["session_id"],
            "session_ref": session["session_ref"],
            "status": session["status"],
            "close_reason": session["close_reason"],
            "media_epoch": session["media_epoch"],
            "capabilities_digest": session["capabilities_digest"],
            "request_digest": session["request_digest"],
            "rooms_created": session["rooms_created"],
        }


class _Handler(http.server.BaseHTTPRequestHandler):
    server: FakeLoqumGatewayServer

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        return

    def _require_project_id(self) -> str | None:
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Bearer ") or len(auth) <= 7:
            self._send_json(401, {"error": "unauthorized"})
            return None
        return derive_project_id_from_jwt(auth[7:].strip())

    def _read_json_body(self) -> Any:
        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length > 0 else b""
        if not raw:
            return {}
        return json.loads(raw.decode("utf-8"))

    def _send_json(self, status: int, payload: dict[str, Any]) -> None:
        encoded = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode(
            "utf-8"
        )
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(encoded)

    def _segments_and_query(self) -> tuple[list[str], dict[str, list[str]]]:
        parsed = urllib.parse.urlsplit(self.path)
        raw_parts = [p for p in parsed.path.split("/") if p]
        segments = [urllib.parse.unquote(p) for p in raw_parts]
        query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
        return segments, query

    def do_GET(self) -> None:  # noqa: N802
        project_id = self._require_project_id()
        if project_id is None:
            return
        segments, query = self._segments_and_query()
        state = self.server.state

        if segments == ["v1", "capabilities"]:
            status, payload = state.handle_capabilities()
            self._send_json(status, payload)
            return

        if len(segments) == 4 and segments[:3] == ["v1", "sessions", "by-ref"]:
            q_proj = query.get("project_id", [None])[0]
            status, payload = state.handle_find_session_by_ref(
                project_id, segments[3], q_proj
            )
            self._send_json(status, payload)
            return

        if (
            len(segments) == 6
            and segments[:2] == ["v1", "sessions"]
            and segments[3:5] == ["voice", "speak"]
        ):
            status, payload = state.handle_find_speak(
                project_id, segments[2], segments[5]
            )
            self._send_json(status, payload)
            return

        if (
            len(segments) == 4
            and segments[:2] == ["v1", "sessions"]
            and segments[3] == "events"
        ):
            raw_after = query.get("after_seq", ["0"])[0]
            try:
                after_seq = int(raw_after)
            except ValueError:
                self._send_json(400, {"error": "invalid_after_seq"})
                return
            status, payload = state.handle_pull_events(
                project_id, segments[2], after_seq
            )
            self._send_json(status, payload)
            return

        if (
            len(segments) == 4
            and segments[:2] == ["v1", "sessions"]
            and segments[3] == "usage"
        ):
            attempt = query.get("attempt", [""])[0]
            status, payload = state.handle_usage(project_id, segments[2], attempt)
            self._send_json(status, payload)
            return

        self._send_json(404, {"error": "not_found"})

    def do_PUT(self) -> None:  # noqa: N802
        project_id = self._require_project_id()
        if project_id is None:
            return
        segments, _ = self._segments_and_query()
        try:
            body = self._read_json_body()
        except Exception:
            self._send_json(400, {"error": "invalid_json"})
            return

        if (
            len(segments) == 6
            and segments[:2] == ["v1", "sessions"]
            and segments[3:5] == ["voice", "utterances"]
        ):
            status, payload = self.server.state.handle_open_utterance(
                project_id, segments[2], segments[5], body
            )
            self._send_json(status, payload)
            return

        self._send_json(404, {"error": "not_found"})

    def do_POST(self) -> None:  # noqa: N802
        project_id = self._require_project_id()
        if project_id is None:
            return
        segments, _ = self._segments_and_query()
        try:
            body = self._read_json_body()
        except Exception:
            self._send_json(400, {"error": "invalid_json"})
            return
        state = self.server.state

        if segments == ["v1", "sessions"]:
            status, payload, should_drop = state.handle_create_session(project_id, body)
            if should_drop:
                # Simulate lost response after durable creation by dropping socket.
                self.close_connection = True
                return
            self._send_json(status, payload)
            return

        if (
            len(segments) == 7
            and segments[:2] == ["v1", "sessions"]
            and segments[3:5] == ["voice", "utterances"]
            and segments[6] == "finalize"
        ):
            status, payload = state.handle_finalize_utterance(
                project_id, segments[2], segments[5], body
            )
            self._send_json(status, payload)
            return

        if (
            len(segments) == 5
            and segments[:2] == ["v1", "sessions"]
            and segments[3:] == ["voice", "speak"]
        ):
            status, payload = state.handle_speak(project_id, segments[2], body)
            self._send_json(status, payload)
            return

        if (
            len(segments) == 5
            and segments[:2] == ["v1", "sessions"]
            and segments[3:] == ["voice", "interrupt"]
        ):
            status, payload = state.handle_interrupt(project_id, segments[2], body)
            self._send_json(status, payload)
            return

        if (
            len(segments) == 6
            and segments[:2] == ["v1", "sessions"]
            and segments[3:] == ["voice", "interactive", "ack"]
        ):
            status, payload = state.handle_interactive_ack(
                project_id, segments[2], body
            )
            self._send_json(status, payload)
            return

        if (
            len(segments) == 4
            and segments[:2] == ["v1", "sessions"]
            and segments[3] == "close"
        ):
            status, payload = state.handle_close_session(project_id, segments[2], body)
            self._send_json(status, payload)
            return

        self._send_json(404, {"error": "not_found"})


class FakeLoqumGatewayServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        server_address: tuple[str, int],
        drop_session_response_once: set[str] | None = None,
    ) -> None:
        self.state = GatewayState(
            drop_session_response_once=drop_session_response_once
        )
        super().__init__(server_address, _Handler)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Deterministic loopback HTTP fake-gateway for Loqum voice/1"
    )
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument(
        "--drop-session-response-once",
        action="append",
        default=[],
        help="Persist POST /v1/sessions for this session_ref then drop the first HTTP response.",
    )
    args = parser.parse_args(argv)

    server = FakeLoqumGatewayServer(
        (args.host, args.port),
        drop_session_response_once=set(args.drop_session_response_once),
    )
    host, port = server.server_address[:2]
    print(f"http://{host}:{port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
