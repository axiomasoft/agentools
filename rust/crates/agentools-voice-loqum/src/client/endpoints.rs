//! Typed voice/1 gateway endpoint methods.
use super::{
    Client, Error, Result,
    schema::{assert_no_product_fields, normalize_closures, validate},
};
use reqwest::Method;
use serde_json::Value;
use unicode_normalization::UnicodeNormalization;

impl Client {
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
        assert_no_product_fields(body)?;
        let session_ref = body
            .get("host")
            .and_then(|h| h.get("session_ref"))
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty());
        let digest = body
            .get("host_capabilities_digest")
            .and_then(Value::as_str)
            .filter(|s| s.starts_with("sha-256:") && s.len() == 72);
        if session_ref.is_none() || digest.is_none() {
            return Err(Error::Invalid("session"));
        }
        self.request(Method::POST, &["sessions"], None, Some(body))
            .await
    }

    /// Recover even a closed session by opaque host reference (`None` on 404).
    pub async fn find_session_by_ref(&self, reference: &str) -> Result<Option<Value>> {
        self.request_optional(
            Method::GET,
            &["sessions", "by-ref", reference],
            None,
            None,
            true,
        )
        .await
    }

    /// Open a memo or live stream.
    pub async fn open_utterance(&self, id: &str, key: &str, body: &Value) -> Result<Value> {
        assert_no_product_fields(body)?;
        validate("UtteranceOpenRequest", body)?;
        self.request(
            Method::PUT,
            &["sessions", id, "voice", "utterances", key],
            None,
            Some(body),
        )
        .await
    }

    /// Submit final evidence and densely positioned NFC segments (validated post-NFC).
    pub async fn finalize_utterance(&self, id: &str, key: &str, body: &Value) -> Result<Value> {
        assert_no_product_fields(body)?;
        let mut payload = body.clone();
        let segments = payload
            .get_mut("segments")
            .and_then(Value::as_array_mut)
            .ok_or(Error::Invalid("segments"))?;
        for (i, seg) in segments.iter_mut().enumerate() {
            let map = seg.as_object_mut().ok_or(Error::Invalid("segments"))?;
            if map.get("position").and_then(Value::as_u64) != Some(i as u64) {
                return Err(Error::Invalid("position"));
            }
            let text = map
                .get("text")
                .and_then(Value::as_str)
                .ok_or(Error::Invalid("text"))?;
            let normalized: String = text.nfc().collect();
            if normalized.is_empty() || normalized.chars().count() > 4096 {
                return Err(Error::Invalid("text"));
            }
            map.insert("text".into(), Value::String(normalized));
        }
        validate("UtteranceFinalizeRequest", &payload)?;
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
        assert_no_product_fields(body)?;
        validate("SpeakRequest", body)?;
        self.request(
            Method::POST,
            &["sessions", id, "voice", "speak"],
            None,
            Some(body),
        )
        .await
    }

    /// Recover a lost speak acknowledgement (`None` on 404).
    pub async fn find_speak(&self, id: &str, key: &str) -> Result<Option<Value>> {
        self.request_optional(
            Method::GET,
            &["sessions", id, "voice", "speak", key],
            None,
            None,
            true,
        )
        .await
    }

    /// Interrupt the indicated generation and media epoch.
    pub async fn interrupt(&self, id: &str, body: &Value) -> Result<Value> {
        assert_no_product_fields(body)?;
        let valid_gen = body
            .get("generation_epoch")
            .and_then(Value::as_u64)
            .is_some_and(|v| v >= 1);
        let valid_media = body
            .get("media_epoch")
            .and_then(Value::as_u64)
            .is_some_and(|v| v >= 1);
        let valid_reason = body
            .get("reason")
            .and_then(Value::as_str)
            .is_some_and(|s| !s.is_empty());
        if !valid_gen || !valid_media || !valid_reason {
            return Err(Error::Invalid("interrupt"));
        }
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
        assert_no_product_fields(body)?;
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
        assert_no_product_fields(body)?;
        if !body.is_object() {
            return Err(Error::Invalid("close_session"));
        }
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
