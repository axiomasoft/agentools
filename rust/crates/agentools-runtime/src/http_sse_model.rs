//! C4 SSE accepts JSON part deltas followed by a finish event or [DONE].
use crate::model_port::*;
use agentools_core::jcs;
use reqwest::{Client, StatusCode, Url};
use serde_json::Value;
use std::net::IpAddr;
use tokio::time::{Duration, timeout};

const MAX_RESPONSE_BYTES: usize = 8 * 1024 * 1024;
const MAX_EVENT_BYTES: usize = 512 * 1024;
const MAX_PARTS: usize = 4096;

/// Outbound endpoint security policy (HTTPS required by default).
#[derive(Debug, Clone, Copy, Default)]
pub struct EndpointPolicy {
    /// Permit plaintext `http://` only for loopback hosts (`localhost`, `127.0.0.1`, `::1`).
    pub allow_insecure_loopback: bool,
}

impl EndpointPolicy {
    /// Parse and validate an outbound HTTP(S) endpoint URL.
    pub fn validate(self, endpoint: &str) -> crate::Result<Url> {
        if endpoint.contains(['\r', '\n', '\0']) {
            return Err("invalid model endpoint".into());
        }
        let url = Url::parse(endpoint).map_err(|_| "invalid model endpoint")?;
        if !url.username().is_empty()
            || url.password().is_some()
            || url.fragment().is_some()
            || url.host_str().is_none()
        {
            return Err("invalid model endpoint".into());
        }
        let is_loopback = is_loopback_host(url.host_str().unwrap_or_default());
        match url.scheme() {
            "https" => {}
            "http" if self.allow_insecure_loopback && is_loopback => {}
            _ => return Err("insecure model endpoint".into()),
        }
        if !is_loopback && is_private_or_metadata_host(url.host_str().unwrap_or_default()) {
            return Err("blocked model endpoint host".into());
        }
        Ok(url)
    }
}

fn is_loopback_host(host: &str) -> bool {
    let bare = host.trim_start_matches('[').trim_end_matches(']');
    if bare.eq_ignore_ascii_case("localhost") {
        return true;
    }
    bare.parse::<IpAddr>().is_ok_and(|ip| ip.is_loopback())
}

fn is_private_or_metadata_host(host: &str) -> bool {
    let bare = host.trim_start_matches('[').trim_end_matches(']');
    let Ok(ip) = bare.parse::<IpAddr>() else {
        return false;
    };
    match ip {
        IpAddr::V4(v4) => {
            v4.is_private()
                || v4.is_link_local()
                || v4.is_unspecified()
                || v4.is_multicast()
                || v4.is_broadcast()
        }
        IpAddr::V6(v6) => {
            v6.is_unspecified()
                || v6.is_multicast()
                || v6.is_unique_local()
                || v6.is_unicast_link_local()
        }
    }
}

/// A single POST with redirects and transport retries disabled.
pub struct HttpSseModel {
    client: Client,
    url: Url,
}

impl HttpSseModel {
    /// Resolve an HTTPS endpoint with default strict policy.
    pub fn new(endpoint: &str) -> crate::Result<Self> {
        Self::with_policy(endpoint, EndpointPolicy::default())
    }

    /// Resolve an endpoint under an explicit [`EndpointPolicy`].
    pub fn with_policy(endpoint: &str, policy: EndpointPolicy) -> crate::Result<Self> {
        let url = policy.validate(endpoint)?;
        let client = Client::builder()
            .retry(reqwest::retry::never())
            .redirect(reqwest::redirect::Policy::none())
            .min_tls_version(reqwest::tls::Version::TLS_1_2)
            .connect_timeout(Duration::from_secs(10))
            .http1_only()
            .pool_max_idle_per_host(0)
            .build()?;
        Ok(Self { client, url })
    }

    async fn send(&self, r: ModelCallRequest) -> Result<ModelCallOutcome, &'static str> {
        let post = self
            .client
            .post(self.url.clone())
            .header("accept", "text/event-stream")
            .json(&r);
        let mut response = match timeout(Duration::from_millis(r.limits.ttfb_ms), post.send())
            .await
            .map_err(|_| "ttfb_timeout")?
        {
            Ok(response) => response,
            Err(e) if e.is_connect() || e.is_builder() => {
                return Ok(ModelCallOutcome::RefusedBeforeSend {
                    code: "connection_refused".into(),
                });
            }
            Err(_) => return Err("transport"),
        };
        if response.status() == StatusCode::TOO_MANY_REQUESTS {
            return Ok(ModelCallOutcome::RefusedBeforeSend { code: "429".into() });
        }
        if !response.status().is_success() {
            return Err("http_status");
        }
        if let Some(ct) = response
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
        {
            let media = ct.split(';').next().unwrap_or_default().trim();
            if !media.eq_ignore_ascii_case("text/event-stream") {
                return Err("invalid_content_type");
            }
        }
        let mut stream = Stream::default();
        let mut size = 0;
        while let Some(chunk) = response.chunk().await.map_err(|_| "stream_interrupted")? {
            size += chunk.len();
            if size > MAX_RESPONSE_BYTES {
                return Err("response_too_large");
            }
            for byte in chunk {
                if let Some(result) = stream.push(byte)? {
                    return Ok(result);
                }
            }
        }
        Err("stream_interrupted")
    }
}

impl ModelPort for HttpSseModel {
    async fn call(&self, r: ModelCallRequest) -> ModelCallOutcome {
        match timeout(Duration::from_millis(r.limits.total_ms), self.send(r))
            .await
            .unwrap_or(Err("total_timeout"))
        {
            Ok(outcome) => outcome,
            Err(cause) => ModelCallOutcome::UncertainAfterSend {
                cause: cause.into(),
            },
        }
    }
}

#[derive(Default)]
struct Stream {
    line: Vec<u8>,
    event_bytes: usize,
    cr: bool,
    data: Vec<String>,
    parts: Vec<Value>,
    provider: String,
    usage: Usage,
}

impl Stream {
    fn push(&mut self, byte: u8) -> Result<Option<ModelCallOutcome>, &'static str> {
        let skip = self.cr && byte == b'\n';
        self.cr = byte == b'\r';
        if skip {
            return Ok(None);
        }
        if !self.cr && byte != b'\n' {
            if self.line.len() >= MAX_EVENT_BYTES {
                return Err("event_too_large");
            }
            self.line.push(byte);
            return Ok(None);
        }
        let line = String::from_utf8(std::mem::take(&mut self.line)).map_err(|_| "invalid_utf8")?;
        if let Some(data) = line.strip_prefix("data:") {
            let chunk = data.strip_prefix(' ').unwrap_or(data);
            self.event_bytes += chunk.len();
            if self.event_bytes > MAX_EVENT_BYTES {
                return Err("event_too_large");
            }
            self.data.push(chunk.to_owned());
        }
        if !line.is_empty() || self.data.is_empty() {
            return Ok(None);
        }
        let data = self.data.join("\n");
        self.data.clear();
        self.event_bytes = 0;
        let finish = if data == "[DONE]" {
            "stop".to_owned()
        } else {
            let event = jcs::parse(&data).map_err(|_| "invalid_json")?;
            if !event.is_object() || event.get("error").is_some() {
                return Err("invalid_event");
            }
            if let Some(parts) = event.get("parts").and_then(Value::as_array) {
                if self.parts.len() + parts.len() > MAX_PARTS {
                    return Err("too_many_parts");
                }
                self.parts.extend_from_slice(parts);
            }
            if let Some(delta) = event.get("delta") {
                if self.parts.len() >= MAX_PARTS {
                    return Err("too_many_parts");
                }
                self.parts.push(delta.clone());
            }
            if let Some(id) = event.get("provider_ref").and_then(Value::as_str) {
                self.provider = id.into();
            }
            if let Some(stats) = event.get("usage").and_then(Value::as_object) {
                self.usage = Usage::Known(stats.clone());
            }
            let Some(reason) = event.get("finish_reason").and_then(Value::as_str) else {
                return Ok(None);
            };
            reason.to_owned()
        };
        if self.parts.is_empty() {
            return Err("empty_response");
        }
        Ok(Some(ModelCallOutcome::Completed {
            parts: std::mem::take(&mut self.parts),
            finish_reason: finish,
            provider_ref: std::mem::take(&mut self.provider),
            usage: std::mem::take(&mut self.usage),
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn multiline_and_crlf() -> Result<(), &'static str> {
        let mut stream = Stream::default();
        for b in ": ping\r\n\r\ndata: {\"delta\":\r\ndata: \"да\"}\r\n\r\ndata: [DONE]\n\n".bytes()
        {
            if let Some(ModelCallOutcome::Completed { parts, .. }) = stream.push(b)? {
                assert_eq!(parts, ["да"]);
                return Ok(());
            }
        }
        Err("no completion")
    }

    #[test]
    fn endpoint_policy_blocks_insecure_userinfo_and_ssrf() {
        let strict = EndpointPolicy::default();
        assert!(strict.validate("https://api.example.com/model").is_ok());
        assert!(strict.validate("http://127.0.0.1:8080/model").is_err());
        assert!(
            strict
                .validate("https://user:pass@api.example.com/model")
                .is_err()
        );
        assert!(
            strict
                .validate("https://169.254.169.254/latest/meta-data")
                .is_err()
        );
        assert!(strict.validate("https://10.0.0.1/model").is_err());

        let loopback = EndpointPolicy {
            allow_insecure_loopback: true,
        };
        assert!(loopback.validate("http://127.0.0.1:8080/model").is_ok());
        assert!(loopback.validate("http://example.com/model").is_err());
    }

    #[test]
    fn rejects_duplicate_keys_in_sse_event() {
        let mut stream = Stream::default();
        let mut err = None;
        for b in "data: {\"delta\":\"a\",\"delta\":\"b\"}\n\n".bytes() {
            if let Err(e) = stream.push(b) {
                err = Some(e);
                break;
            }
        }
        assert_eq!(err, Some("invalid_json"));
    }
}
