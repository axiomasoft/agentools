//! C4 SSE accepts JSON part deltas followed by a finish event or [DONE].
use crate::model_port::*;
use reqwest::{Client, StatusCode, Url};
use serde_json::Value;
use tokio::time::{Duration, timeout};

/// A single POST with redirects and transport retries disabled.
pub struct HttpSseModel {
    client: Client,
    url: Url,
}

impl HttpSseModel {
    /// Resolve the endpoint before admitting work.
    pub fn new(endpoint: &str) -> crate::Result<Self> {
        let url = Url::parse(endpoint)?;
        if !matches!(url.scheme(), "http" | "https") {
            return Err("invalid model endpoint".into());
        }
        let client = Client::builder()
            .retry(reqwest::retry::never())
            .redirect(reqwest::redirect::Policy::none())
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
        let mut stream = Stream::default();
        let mut size = 0;
        while let Some(chunk) = response.chunk().await.map_err(|_| "stream_interrupted")? {
            size += chunk.len();
            if size > 8 * 1024 * 1024 {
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
            self.line.push(byte);
            return Ok(None);
        }
        let line = String::from_utf8(std::mem::take(&mut self.line)).map_err(|_| "invalid_utf8")?;
        if let Some(data) = line.strip_prefix("data:") {
            self.data
                .push(data.strip_prefix(' ').unwrap_or(data).to_owned())
        }
        if !line.is_empty() || self.data.is_empty() {
            return Ok(None);
        }
        let data = self.data.join("\n");
        self.data.clear();
        let finish = if data == "[DONE]" {
            "stop".to_owned()
        } else {
            let event: Value = serde_json::from_str(&data).map_err(|_| "invalid_json")?;
            if !event.is_object() || event.get("error").is_some() {
                return Err("invalid_event");
            }
            if let Some(parts) = event.get("parts").and_then(Value::as_array) {
                self.parts.extend_from_slice(parts)
            }
            if let Some(delta) = event.get("delta") {
                self.parts.push(delta.clone())
            }
            if let Some(id) = event.get("provider_ref").and_then(Value::as_str) {
                self.provider = id.into()
            }
            if let Some(stats) = event.get("usage").and_then(Value::as_object) {
                self.usage = Usage::Known(stats.clone())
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
}
