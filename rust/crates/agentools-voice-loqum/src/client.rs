//! Authenticated voice/1 gateway calls. Project scope comes from the JWT.
use reqwest::{Method, StatusCode, Url};
use serde_json::{Value, json};
use std::{sync::OnceLock, time::Duration};
use unicode_normalization::UnicodeNormalization;

/// Typed failures retain gateway conflict codes.
#[derive(Debug, thiserror::Error)]
#[allow(missing_docs)]
pub enum Error {
    #[error(transparent)]
    Transport(#[from] reqwest::Error),
    #[error("{status}: {body}")]
    Gateway { status: StatusCode, body: Value },
    #[error("invalid voice/1 {0}")]
    Invalid(&'static str),
}
type Result<T> = std::result::Result<T, Error>;

/// Gateway configured by the host, independent of media dependencies.
pub struct Client {
    base: Url,
    http: reqwest::Client,
    jwt: String,
}

fn validate(name: &'static str, body: &Value) -> Result<()> {
    static SCHEMA: OnceLock<Value> = OnceLock::new();
    let schema = SCHEMA.get_or_init(|| serde_json::from_str(SCHEMA_JSON).unwrap_or_default());
    let contract = json!({"$defs":schema["$defs"],"$ref":format!("#/$defs/{name}")});
    if !jsonschema::validator_for(&contract)
        .map_err(|_| Error::Invalid(name))?
        .is_valid(body)
    {
        return Err(Error::Invalid(name));
    }
    Ok(())
}

fn normalize_closures(value: &mut Value) {
    match value {
        Value::Array(events) => events.iter_mut().for_each(normalize_closures),
        Value::Object(object) => {
            for (key, field) in object {
                if matches!(key.as_str(), "close_reason" | "closure_reason") {
                    if let Some(reason) = field.as_str()
                        && !matches!(
                            reason,
                            "source_revoked"
                                | "response_superseded"
                                | "session_closed"
                                | "consent_withdrawn"
                                | "media_reset"
                                | "stream_timeout"
                                | "reaped"
                                | "superseded"
                        )
                    {
                        *field = json!("terminal_unknown");
                    }
                } else {
                    normalize_closures(field);
                }
            }
        }
        _ => {}
    }
}

impl Client {
    /// Set the gateway origin and bearer token.
    pub fn new(origin: &str, jwt: String) -> Result<Self> {
        let base = Url::parse(origin).map_err(|_| Error::Invalid("origin"))?;
        if !matches!(base.scheme(), "http" | "https")
            || base.query().is_some()
            || base.fragment().is_some()
        {
            return Err(Error::Invalid("origin"));
        }
        let http = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .timeout(Duration::from_secs(30))
            .build()?;
        Ok(Self { base, http, jwt })
    }

    async fn request(
        &self,
        method: Method,
        path: &[&str],
        query: Option<(&str, &str)>,
        body: Option<&Value>,
    ) -> Result<Value> {
        let mut url = self.base.clone();
        if path
            .iter()
            .any(|s| matches!(*s, "" | "." | "..") || s.chars().count() > 256)
        {
            return Err(Error::Invalid("identifier"));
        }
        url.path_segments_mut()
            .map_err(|_| Error::Invalid("origin"))?
            .pop_if_empty()
            .push("v1")
            .extend(path);
        if let Some((key, value)) = query {
            url.query_pairs_mut().append_pair(key, value);
        }
        let mut request = self.http.request(method, url).bearer_auth(&self.jwt);
        if let Some(value) = body {
            request = request.json(value)
        }
        let response = request.send().await?;
        let status = response.status();
        if !status.is_success() {
            return Err(Error::Gateway {
                status,
                body: response.json().await.unwrap_or_default(),
            });
        }
        if status == StatusCode::NO_CONTENT {
            return Ok(Value::Null);
        }
        Ok(response.json().await?)
    }

    /// Discover the features and digest to pin on session creation.
    pub async fn capabilities(&self) -> Result<Value> {
        let result = self
            .request(Method::GET, &["capabilities"], None, None)
            .await?;
        validate("CapabilitiesResponse", &result)?;
        Ok(result)
    }
    /// Create or recover the host's session.
    pub async fn open_session(&self, body: &Value) -> Result<Value> {
        if body
            .get("host")
            .and_then(|h| h.get("session_ref"))
            .and_then(Value::as_str)
            .is_none()
            || body
                .get("host_capabilities_digest")
                .and_then(Value::as_str)
                .is_none()
        {
            return Err(Error::Invalid("session"));
        }
        self.request(Method::POST, &["sessions"], None, Some(body))
            .await
    }
    /// Recover even a closed session by opaque host reference.
    pub async fn find_session_by_ref(&self, reference: &str) -> Result<Value> {
        self.request(Method::GET, &["sessions", "by-ref", reference], None, None)
            .await
    }
    /// Open a memo or live stream.
    pub async fn open_utterance(&self, id: &str, key: &str, body: &Value) -> Result<Value> {
        validate("UtteranceOpenRequest", body)?;
        self.request(
            Method::PUT,
            &["sessions", id, "voice", "utterances", key],
            None,
            Some(body),
        )
        .await
    }
    /// Submit final evidence and densely positioned NFC segments.
    pub async fn finalize_utterance(&self, id: &str, key: &str, body: &Value) -> Result<Value> {
        validate("UtteranceFinalizeRequest", body)?;
        let mut payload = body.clone();
        for (i, s) in payload
            .get_mut("segments")
            .and_then(Value::as_array_mut)
            .ok_or(Error::Invalid("segments"))?
            .iter_mut()
            .enumerate()
        {
            if s["position"] != i {
                return Err(Error::Invalid("position"));
            }
            s["text"] = Value::String(
                s["text"]
                    .as_str()
                    .ok_or(Error::Invalid("text"))?
                    .nfc()
                    .collect(),
            );
        }
        self.request(
            Method::POST,
            &["sessions", id, "voice", "utterances", key, "finalize"],
            None,
            Some(&payload),
        )
        .await
    }
    /// Submit a host generation for playout.
    pub async fn speak(&self, id: &str, body: &Value) -> Result<Value> {
        validate("SpeakRequest", body)?;
        self.request(
            Method::POST,
            &["sessions", id, "voice", "speak"],
            None,
            Some(body),
        )
        .await
    }
    /// Recover a lost speak acknowledgement.
    pub async fn find_speak(&self, id: &str, key: &str) -> Result<Value> {
        self.request(
            Method::GET,
            &["sessions", id, "voice", "speak", key],
            None,
            None,
        )
        .await
    }
    /// Interrupt the indicated generation and media epoch.
    pub async fn interrupt(&self, id: &str, body: &Value) -> Result<Value> {
        self.request(
            Method::POST,
            &["sessions", id, "voice", "interrupt"],
            None,
            Some(body),
        )
        .await
    }
    /// Proxy the authenticated participant's acknowledgement.
    pub async fn acknowledge_interactive_command(&self, id: &str, body: &Value) -> Result<Value> {
        validate("InteractiveAckRequest", body)?;
        self.request(
            Method::POST,
            &["sessions", id, "voice", "interactive", "ack"],
            None,
            Some(body),
        )
        .await
    }
    /// Pull ordered events or a compacted snapshot, retaining tombstones.
    pub async fn pull_events(&self, id: &str, after_seq: u64) -> Result<Value> {
        let mut batch = self
            .request(
                Method::GET,
                &["sessions", id, "events"],
                Some(("after_seq", &after_seq.to_string())),
                None,
            )
            .await?;
        normalize_closures(&mut batch);
        Ok(batch)
    }
    /// Close independently of receipt collection.
    pub async fn close_session(&self, id: &str, body: &Value) -> Result<Value> {
        self.request(Method::POST, &["sessions", id, "close"], None, Some(body))
            .await
    }
    /// Read provisional or final usage for a host attempt.
    pub async fn read_usage_receipt(&self, id: &str, attempt: &str) -> Result<Value> {
        let result = self
            .request(
                Method::GET,
                &["sessions", id, "usage"],
                Some(("attempt", attempt)),
                None,
            )
            .await?;
        validate("UsageReceipt", &result)?;
        Ok(result)
    }
}

// Frozen voice-v1-contract.schema.json, embedded for standalone builds.
const SCHEMA_JSON: &str = r##"
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "https://axiomasoft.dev/schemas/loqum/voice-v1-contract.schema.json",
  "title": "Loqum Universal OCI Plugin Contract voice/1",
  "description": "Canonical request/response/event definitions for voice/1 (D15-D17). Zero school-specific fields. Portable regex subset only.",
  "$defs": {
    "Identifier": {
      "type": "string",
      "minLength": 1,
      "maxLength": 256
    },
    "Sha256Digest": {
      "type": "string",
      "pattern": "^sha-256:[0-9a-f]{64}$"
    },
    "CapabilitiesResponse": {
      "type": "object",
      "additionalProperties": false,
      "required": ["contract", "capabilities_digest", "gateway_version", "features", "closure_reasons"],
      "properties": {
        "contract": { "const": "voice-capabilities/1" },
        "capabilities_digest": { "$ref": "#/$defs/Sha256Digest" },
        "gateway_version": { "type": "string", "minLength": 1, "maxLength": 64 },
        "features": {
          "type": "object",
          "additionalProperties": false,
          "required": ["dictation", "live_audio", "playout_receipts", "interactive_ack", "recording", "usage_receipt"],
          "properties": {
            "dictation": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "live_audio": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "playout_receipts": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "interactive_ack": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "recording": { "type": "string", "enum": ["ready", "degraded", "disabled"] },
            "usage_receipt": { "type": "string", "enum": ["ready", "degraded", "disabled"] }
          }
        },
        "closure_reasons": {
          "type": "array",
          "minItems": 1,
          "uniqueItems": true,
          "items": {
            "type": "string",
            "pattern": "^[a-z][a-z0-9_]{1,63}$"
          }
        }
      }
    },
    "AudioEvidence": {
      "oneOf": [
        {
          "type": "object",
          "additionalProperties": false,
          "required": ["kind", "ref", "sha256"],
          "properties": {
            "kind": { "const": "artifact_sha256" },
            "ref": { "$ref": "#/$defs/Identifier" },
            "sha256": { "$ref": "#/$defs/Sha256Digest" }
          }
        },
        {
          "type": "object",
          "additionalProperties": false,
          "required": ["kind", "reason"],
          "properties": {
            "kind": { "const": "not_retained" },
            "reason": { "type": "string", "enum": ["no_recording_consent", "policy"] }
          }
        }
      ]
    },
    "UtteranceOpenRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": ["mode", "binding_key", "media_epoch", "auth_revision", "context_revision", "open_deadline_at"],
      "properties": {
        "mode": { "type": "string", "enum": ["voice_memo", "live_stream"] },
        "binding_key": { "$ref": "#/$defs/Identifier" },
        "participant_track": { "type": ["string", "null"], "maxLength": 128 },
        "media_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "auth_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "context_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "open_deadline_at": { "type": "string", "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$" },
        "audio_evidence": {
          "oneOf": [{ "type": "null" }, { "$ref": "#/$defs/AudioEvidence" }]
        }
      }
    },
    "UtteranceSegment": {
      "type": "object",
      "additionalProperties": false,
      "required": ["segment_id", "position", "text", "start_ms", "end_ms"],
      "properties": {
        "segment_id": { "$ref": "#/$defs/Identifier" },
        "position": { "type": "integer", "minimum": 0, "maximum": 255 },
        "text": { "type": "string", "minLength": 1, "maxLength": 4096 },
        "start_ms": { "type": "integer", "minimum": 0, "maximum": 3600000 },
        "end_ms": { "type": "integer", "minimum": 1, "maximum": 3600000 }
      }
    },
    "UtteranceFinalizeRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": ["media_epoch", "auth_revision", "context_revision", "audio_evidence", "segments"],
      "properties": {
        "media_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "auth_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "context_revision": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "audio_evidence": { "$ref": "#/$defs/AudioEvidence" },
        "segments": {
          "type": "array",
          "minItems": 1,
          "maxItems": 256,
          "items": { "$ref": "#/$defs/UtteranceSegment" }
        }
      }
    },
    "SpeakRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": [
        "binding_key",
        "speak_key",
        "host_generation_ref",
        "media_epoch",
        "response_ref",
        "response_version",
        "response_hash",
        "display_text",
        "spoken_text"
      ],
      "properties": {
        "binding_key": { "$ref": "#/$defs/Identifier" },
        "speak_key": { "$ref": "#/$defs/Identifier" },
        "host_generation_ref": { "$ref": "#/$defs/Identifier" },
        "media_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "response_ref": { "$ref": "#/$defs/Identifier" },
        "response_version": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "response_hash": { "$ref": "#/$defs/Sha256Digest" },
        "display_text": { "type": "string", "minLength": 1, "maxLength": 65536 },
        "spoken_text": { "type": "string", "minLength": 1, "maxLength": 65536 },
        "word_timing_map_ref": { "type": ["string", "null"], "maxLength": 256 }
      }
    },
    "InteractiveAckRequest": {
      "type": "object",
      "additionalProperties": false,
      "required": ["command_id", "command_revision", "generation_epoch", "observed_through_seq", "ack_key", "participant_identity", "status"],
      "properties": {
        "command_id": { "$ref": "#/$defs/Identifier" },
        "command_revision": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "generation_epoch": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "observed_through_seq": { "type": "integer", "minimum": 0, "maximum": 9007199254740991 },
        "ack_key": { "$ref": "#/$defs/Identifier" },
        "participant_identity": { "$ref": "#/$defs/Identifier" },
        "status": { "type": "string", "enum": ["applied", "skipped", "expired", "revoked_locally"] }
      }
    },
    "UsageReceipt": {
      "type": "object",
      "additionalProperties": false,
      "required": ["receipt_id", "attempt_ref", "status", "revision", "audio_input_ms", "audio_output_ms", "stt_chars", "tts_chars"],
      "properties": {
        "receipt_id": { "$ref": "#/$defs/Identifier" },
        "attempt_ref": { "$ref": "#/$defs/Identifier" },
        "status": { "type": "string", "enum": ["provisional", "final"] },
        "revision": { "type": "integer", "minimum": 1, "maximum": 9007199254740991 },
        "adjusts_receipt_id": { "type": ["string", "null"], "maxLength": 256 },
        "audio_input_ms": { "type": "integer", "minimum": 0, "maximum": 86400000 },
        "audio_output_ms": { "type": "integer", "minimum": 0, "maximum": 86400000 },
        "stt_chars": { "type": "integer", "minimum": 0, "maximum": 10000000 },
        "tts_chars": { "type": "integer", "minimum": 0, "maximum": 10000000 }
      }
    }
  }
}
"##;

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
        thread,
    };

    #[test]
    fn gateway_routes_and_contracts() -> std::result::Result<(), Box<dyn std::error::Error>> {
        let listener = TcpListener::bind("127.0.0.1:0")?;
        let origin = format!("http://{}", listener.local_addr()?);
        let digest = format!("sha-256:{}", "0".repeat(64));
        let capabilities = json!({"contract":"voice-capabilities/1","capabilities_digest":digest,
            "gateway_version":"1","closure_reasons":["session_closed"],"features":{
            "dictation":"ready","live_audio":"disabled","playout_receipts":"ready",
            "interactive_ack":"ready","recording":"disabled","usage_receipt":"degraded"}});
        let receipt = json!({"receipt_id":"receipt","attempt_ref":"a","status":"final","revision":1,
            "audio_input_ms":1,"audio_output_ms":1,"stt_chars":1,"tts_chars":1});
        let server = thread::spawn(move || -> std::io::Result<()> {
            for route in [
                "GET /v1/capabilities",
                "POST /v1/sessions",
                "GET /v1/sessions/by-ref/a%2Fb",
                "PUT /v1/sessions/s/voice/utterances/k",
                "POST /v1/sessions/s/voice/utterances/k/finalize",
                "POST /v1/sessions/s/voice/speak",
                "GET /v1/sessions/s/voice/speak/k",
                "POST /v1/sessions/s/voice/interrupt",
                "POST /v1/sessions/s/voice/interactive/ack",
                "GET /v1/sessions/s/events?after_seq=42",
                "POST /v1/sessions/s/close",
                "GET /v1/sessions/s/usage?attempt=a",
            ] {
                let (mut stream, _) = listener.accept()?;
                stream.set_read_timeout(Some(Duration::from_secs(2)))?;
                let mut reader = BufReader::new(&stream);
                let mut headers = String::new();
                while !headers.ends_with("\r\n\r\n") {
                    if reader.read_line(&mut headers)? == 0 {
                        break;
                    }
                }
                assert!(headers.starts_with(&format!("{route} HTTP/1.1")));
                assert!(headers.contains("authorization: Bearer test\r\n"));
                if let Some(len) = headers
                    .lines()
                    .find_map(|h| h.strip_prefix("content-length: "))
                {
                    let mut body = vec![0; len.parse().unwrap_or_default()];
                    reader.read_exact(&mut body)?;
                    if route.ends_with("finalize") {
                        let parsed = serde_json::from_slice::<Value>(&body)?;
                        let text = parsed
                            .get("segments")
                            .and_then(|s| s.get(0))
                            .and_then(|s| s.get("text"))
                            .and_then(Value::as_str);
                        assert_eq!(text, Some("é"));
                    }
                }
                let response = match route {
                    "GET /v1/capabilities" => capabilities.clone(),
                    "GET /v1/sessions/s/usage?attempt=a" => receipt.clone(),
                    "GET /v1/sessions/s/events?after_seq=42" => {
                        json!({"snapshot_seq":48,"tombstones":[{"closure_reason":"future"}]})
                    }
                    _ => json!({}),
                };
                write!(
                    stream,
                    "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{response}"
                )?;
            }
            Ok(())
        });
        let client = Client::new(&origin, "test".into())?;
        tokio::runtime::Builder::new_current_thread().enable_all().build()?.block_on(async {
            client.capabilities().await?;
            client.open_session(&json!({"host":{"session_ref":"a/b"},"host_capabilities_digest":digest})).await?;
            client.find_session_by_ref("a/b").await?;
            client.open_utterance("s","k",&json!({"mode":"live_stream","binding_key":"b","media_epoch":1,
                "auth_revision":0,"context_revision":0,"open_deadline_at":"2026-01-01T00:00:00Z"})).await?;
            client.finalize_utterance("s","k",&json!({"media_epoch":1,"auth_revision":0,"context_revision":0,
                "audio_evidence":{"kind":"not_retained","reason":"policy"},
                "segments":[{"segment_id":"one","position":0,"text":"e\u{301}","start_ms":0,"end_ms":10}]})).await?;
            assert!(client.speak("s",&json!({})).await.is_err());
            client.speak("s",&json!({"binding_key":"b","speak_key":"k","host_generation_ref":"g",
                "media_epoch":1,"response_ref":"r","response_version":1,"response_hash":digest,
                "display_text":"a","spoken_text":"a"})).await?;
            client.find_speak("s","k").await?;
            client.interrupt("s",&json!({"generation_epoch":1,"media_epoch":1,"reason":"stop"})).await?;
            client.acknowledge_interactive_command("s",&json!({"command_id":"c","command_revision":1,
                "generation_epoch":1,"observed_through_seq":42,"ack_key":"k",
                "participant_identity":"p","status":"applied"})).await?;
            let batch=client.pull_events("s",42).await?;
            let reason = batch
                .get("tombstones")
                .and_then(|t| t.get(0))
                .and_then(|t| t.get("closure_reason"))
                .and_then(Value::as_str);
            assert_eq!(reason, Some("terminal_unknown"));
            client.close_session("s",&json!({})).await?;
            client.read_usage_receipt("s","a").await?;
            Ok::<_,Error>(())
        })?;
        server.join().map_err(|_| "gateway failed")??;
        Ok(())
    }
}
