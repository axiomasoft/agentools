//! Authenticated voice/1 gateway calls. Project scope comes from the JWT.
mod endpoints;
mod schema;
mod transport;

pub use schema::{FORBIDDEN_PRODUCT_KEYS, assert_no_product_fields, normalize_closures};
pub use transport::EndpointPolicy;

use reqwest::StatusCode;
use serde_json::Value;

/// Typed failures retain gateway conflict codes without leaking full bodies.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Outbound HTTP transport failure.
    #[error(transparent)]
    Transport(#[from] reqwest::Error),
    /// Non-success status returned by the voice/1 gateway.
    #[error("{status}: {body}")]
    Gateway {
        /// HTTP status code returned by the gateway.
        status: StatusCode,
        /// Parsed JSON body or truncated diagnostic preview (max 256 bytes).
        body: Value,
    },
    /// Invalid request, response, origin, JWT, or contract violation.
    #[error("invalid voice/1 {0}")]
    Invalid(&'static str),
}

/// Convenience result alias for voice/1 operations.
pub type Result<T> = std::result::Result<T, Error>;

/// Gateway client configured by the host, independent of media dependencies.
pub struct Client {
    pub(crate) base: reqwest::Url,
    pub(crate) http: reqwest::Client,
    pub(crate) jwt: String,
}

impl std::fmt::Debug for Client {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Client")
            .field("base", &self.base.as_str())
            .field("jwt", &"[REDACTED]")
            .finish()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
        thread,
        time::Duration,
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
        let client = Client::with_policy(
            &origin,
            "test".into(),
            EndpointPolicy {
                allow_insecure_loopback: true,
            },
        )?;
        tokio::runtime::Builder::new_current_thread().enable_all().build()?.block_on(async {
            client.capabilities().await?;
            client.open_session(&json!({"host":{"session_ref":"a/b"},"host_capabilities_digest":digest})).await?;
            assert!(client.find_session_by_ref("a/b").await?.is_some());
            client.open_utterance("s","k",&json!({"mode":"live_stream","binding_key":"b","media_epoch":1,
                "auth_revision":0,"context_revision":0,"open_deadline_at":"2026-01-01T00:00:00Z"})).await?;
            client.finalize_utterance("s","k",&json!({"media_epoch":1,"auth_revision":0,"context_revision":0,
                "audio_evidence":{"kind":"not_retained","reason":"policy"},
                "segments":[{"segment_id":"one","position":0,"text":"e\u{301}","start_ms":0,"end_ms":10}]})).await?;
            assert!(client.speak("s",&json!({})).await.is_err());
            client.speak("s",&json!({"binding_key":"b","speak_key":"k","host_generation_ref":"g",
                "media_epoch":1,"response_ref":"r","response_version":1,"response_hash":digest,
                "display_text":"a","spoken_text":"a"})).await?;
            assert!(client.find_speak("s","k").await?.is_some());
            client.interrupt("s",&json!({"generation_epoch":1,"media_epoch":1,"reason":"stop"})).await?;
            client.acknowledge_interactive_command("s",&json!({"command_id":"c","command_revision":1,
                "generation_epoch":1,"observed_through_seq":42,"ack_key":"k",
                "participant_identity":"p","status":"applied"})).await?;
            let batch = client.pull_events("s", 42).await?;
            let reason = batch
                .get("tombstones")
                .and_then(|t| t.get(0))
                .and_then(|t| t.get("closure_reason"))
                .and_then(Value::as_str);
            assert_eq!(reason, Some("terminal_unknown"));
            client.close_session("s",&json!({})).await?;
            client.read_usage_receipt("s","a").await?;
            Ok::<_, Error>(())
        })?;
        server.join().map_err(|_| "gateway failed")??;
        Ok(())
    }

    #[test]
    fn rejects_insecure_origin_crlf_jwt_and_product_fields() {
        assert!(Client::new("http://127.0.0.1:8080", "jwt".into()).is_err());
        assert!(Client::new("https://voice.example.com", "bad\r\njwt".into()).is_err());
        assert!(assert_no_product_fields(&json!({"school_id": "s1"})).is_err());
        let mut payload = json!({"tombstones": [{"closure_reason": "unknown_v99"}]});
        normalize_closures(&mut payload);
        assert_eq!(
            payload
                .get("tombstones")
                .and_then(|t| t.get(0))
                .and_then(|t| t.get("closure_reason"))
                .and_then(Value::as_str),
            Some("terminal_unknown")
        );
    }
}
