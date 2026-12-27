//! Hardened HTTP transport for the voice/1 gateway adapter.
use super::{Client, Error, Result, schema::assert_no_product_fields};
use reqwest::{Method, StatusCode, Url};
use serde_json::{Value, json};
use std::{net::IpAddr, time::Duration};

const MAX_RESPONSE_BYTES: usize = 4 * 1024 * 1024;
const MAX_ERROR_PREVIEW_BYTES: usize = 256;

/// Outbound endpoint security policy (HTTPS required by default).
#[derive(Debug, Clone, Copy, Default)]
pub struct EndpointPolicy {
    /// Permit plaintext `http://` only for loopback hosts (`localhost`, `127.0.0.1`, `::1`).
    pub allow_insecure_loopback: bool,
}

impl EndpointPolicy {
    fn validate(self, origin: &str) -> Result<Url> {
        if origin.contains(['\r', '\n', '\0']) {
            return Err(Error::Invalid("origin"));
        }
        let base = Url::parse(origin).map_err(|_| Error::Invalid("origin"))?;
        if !base.username().is_empty()
            || base.password().is_some()
            || base.query().is_some()
            || base.fragment().is_some()
            || base.host_str().is_none()
        {
            return Err(Error::Invalid("origin"));
        }
        let host = base.host_str().unwrap_or_default();
        let loopback = is_loopback_host(host);
        match base.scheme() {
            "https" => {}
            "http" if self.allow_insecure_loopback && loopback => {}
            _ => return Err(Error::Invalid("origin")),
        }
        if !loopback && is_private_or_metadata_host(host) {
            return Err(Error::Invalid("origin"));
        }
        Ok(base)
    }
}

fn is_loopback_host(host: &str) -> bool {
    let bare = host.trim_start_matches('[').trim_end_matches(']');
    bare.eq_ignore_ascii_case("localhost")
        || bare.parse::<IpAddr>().is_ok_and(|ip| ip.is_loopback())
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

fn validate_jwt(jwt: &str) -> Result<()> {
    if jwt.is_empty() || jwt.bytes().any(|b| b < 0x20 || b == 0x7f) {
        return Err(Error::Invalid("jwt"));
    }
    Ok(())
}

async fn read_bounded(mut response: reqwest::Response, max_bytes: usize) -> Result<Vec<u8>> {
    if let Some(len) = response.content_length()
        && len as usize > max_bytes
    {
        return Err(Error::Invalid("response_too_large"));
    }
    let mut buf = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        if buf.len().saturating_add(chunk.len()) > max_bytes {
            return Err(Error::Invalid("response_too_large"));
        }
        buf.extend_from_slice(&chunk);
    }
    Ok(buf)
}

fn error_body_from_bytes(bytes: &[u8]) -> Value {
    if let Ok(parsed) = serde_json::from_slice::<Value>(bytes) {
        return parsed;
    }
    let preview = bytes
        .get(..MAX_ERROR_PREVIEW_BYTES.min(bytes.len()))
        .unwrap_or(bytes);
    json!({ "preview": String::from_utf8_lossy(preview).into_owned() })
}

impl Client {
    /// Set the HTTPS gateway origin and bearer token under strict default policy.
    pub fn new(origin: &str, jwt: String) -> Result<Self> {
        Self::with_policy(origin, jwt, EndpointPolicy::default())
    }

    /// Set the gateway origin and bearer token under an explicit [`EndpointPolicy`].
    pub fn with_policy(origin: &str, jwt: String, policy: EndpointPolicy) -> Result<Self> {
        let base = policy.validate(origin)?;
        validate_jwt(&jwt)?;
        let http = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .min_tls_version(reqwest::tls::Version::TLS_1_2)
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(30))
            .build()?;
        Ok(Self { base, http, jwt })
    }

    pub(crate) async fn request(
        &self,
        method: Method,
        path: &[&str],
        query: Option<(&str, &str)>,
        body: Option<&Value>,
    ) -> Result<Value> {
        Ok(self
            .request_optional(method, path, query, body, false)
            .await?
            .unwrap_or(Value::Null))
    }

    pub(crate) async fn request_optional(
        &self,
        method: Method,
        path: &[&str],
        query: Option<(&str, &str)>,
        body: Option<&Value>,
        allow_404_none: bool,
    ) -> Result<Option<Value>> {
        if let Some(payload) = body {
            assert_no_product_fields(payload)?;
        }
        let mut url = self.base.clone();
        if path.iter().any(|s| {
            matches!(*s, "" | "." | "..")
                || s.chars().count() > 256
                || s.bytes().any(|b| b < 0x20 || b == 0x7f)
        }) {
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
            request = request.json(value);
        }
        let response = request.send().await?;
        let status = response.status();
        if allow_404_none && status == StatusCode::NOT_FOUND {
            return Ok(None);
        }
        if !status.is_success() {
            let bytes = read_bounded(response, MAX_RESPONSE_BYTES)
                .await
                .unwrap_or_default();
            return Err(Error::Gateway {
                status,
                body: error_body_from_bytes(&bytes),
            });
        }
        if status == StatusCode::NO_CONTENT {
            return Ok(Some(Value::Null));
        }
        let bytes = read_bounded(response, MAX_RESPONSE_BYTES).await?;
        let parsed: Value =
            serde_json::from_slice(&bytes).map_err(|_| Error::Invalid("response_json"))?;
        Ok(Some(parsed))
    }
}
