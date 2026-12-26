//! Exercise the real CLI and count requests independently of the model adapter.
use agentools_bot::preset::FRACTIONS;
use agentools_runtime::{
    Result,
    http_sse_model::{EndpointPolicy, HttpSseModel},
    model_port::*,
};
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    process::{Command, Output},
    thread,
    time::Duration,
};

fn cli(db: &str, op: &str, args: &[&str]) -> Result<Output> {
    Ok(Command::new(env!("CARGO_BIN_EXE_agentools-bot"))
        .args([op, db, "M1"])
        .args(args)
        .output()?)
}
#[test]
fn restart_and_conflict() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("bot.db");
    let db = path.to_str().ok_or("path")?;
    let first = cli(db, "run", &["compare"])?;
    assert!(
        first.status.success(),
        "{}",
        String::from_utf8_lossy(&first.stderr)
    );
    let reply: Value = serde_json::from_slice(&first.stdout)?;
    assert_eq!(reply.get("is_scripted"), Some(&json!(true)));
    assert_eq!(reply.pointer("/outcome/parts/1/ref"), Some(&json!("A7:2")));
    for op in ["run", "replay", "inspect"] {
        let args: &[&str] = if op == "inspect" { &[] } else { &["compare"] };
        assert_eq!(cli(db, op, args)?.stdout, first.stdout);
    }
    let conflict = cli(db, "run", &["changed"])?;
    assert!(!conflict.status.success());
    assert!(String::from_utf8_lossy(&conflict.stderr).contains("Conflict"));
    let conn = agentools_store_sqlite::conn::open(db)?;
    let counts: (i64, i64, i64, i64) = conn
        .query_row(
            "SELECT
         (SELECT count(*) FROM agt_turns),
         (SELECT count(*) FROM agt_messages),
         (SELECT count(*) FROM agt_attempts WHERE kind='model'),
         (SELECT count(*) FROM agt_attempts WHERE kind='tool')",
            [],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
        )
        .map_err(agentools_store_sqlite::Error::from)?;
    assert_eq!(counts, (1, 2, 1, 1));
    Ok(())
}

#[test]
fn missing_ports_fail_before_admission() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("bot.db");
    let spec = dir.path().join("bad.json");
    for (name, value) in [
        ("model", json!("missing")),
        ("history", json!("chatom")),
        ("tools", json!(["missing.read"])),
        ("voice_plugin", json!("voice.missing")),
        ("revision", json!(0)),
    ] {
        let mut raw: Value = serde_json::from_str(FRACTIONS)?;
        raw.as_object_mut()
            .ok_or("spec must be an object")?
            .insert(name.to_owned(), value);
        std::fs::write(&spec, raw.to_string())?;
        assert!(
            !cli(
                path.to_str().ok_or("db")?,
                "run",
                &["hi", "--spec", spec.to_str().ok_or("spec")?]
            )?
            .status
            .success()
        );
        assert!(!path.exists());
    }
    Ok(())
}

// The final empty connection stops the observer after the caller has returned.
// Every accepted POST, including any retry, is read and counted.
fn observe<T>(
    status: u16,
    data: &'static str,
    delay_ms: u64,
    call: impl FnOnce(&str) -> Result<T>,
) -> Result<(T, Value)> {
    let listener = TcpListener::bind("127.0.0.1:0")?;
    let addr = listener.local_addr()?;
    let server = thread::spawn(move || -> std::io::Result<Vec<Value>> {
        let mut requests = vec![];
        for stream in listener.incoming() {
            let mut stream = stream?;
            stream.set_read_timeout(Some(Duration::from_secs(3)))?;
            let mut reader = BufReader::new(&stream);
            let mut line = String::new();
            if reader.read_line(&mut line)? == 0 {
                break;
            }
            assert!(line.starts_with("POST "));
            let mut len = 0;
            loop {
                line.clear();
                if reader.read_line(&mut line)? == 0 || line == "\r\n" {
                    break;
                }
                if let Some(size) = line.to_lowercase().strip_prefix("content-length:") {
                    len = size.trim().parse().unwrap_or_default()
                }
            }
            let mut payload = vec![0; len];
            reader.read_exact(&mut payload)?;
            requests.push(serde_json::from_slice(&payload)?);
            if delay_ms > 0 {
                thread::sleep(Duration::from_millis(delay_ms))
            }
            let _ = write!(
                stream,
                "HTTP/1.1 {status} Test\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{data}"
            );
        }
        Ok(requests)
    });
    let result = call(&format!("http://{addr}/model"));
    drop(TcpStream::connect(addr)?);
    let requests = server.join().map_err(|_| "observer failed")??;
    assert_eq!(requests.len(), 1);
    let first = requests.first().ok_or("expected one request")?.clone();
    Ok((result?, first))
}

#[test]
fn http_swap_and_restart() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("bot.db");
    let db = path.to_str().ok_or("db")?;
    let (reply, request) = observe(
        200,
        "data: {\"parts\":[\"hello\"],\"finish_reason\":\"stop\",\"provider_ref\":\"real\"}\n\n",
        0,
        |url| {
            let args = ["compare", "--http", url];
            let result = cli(db, "run", &args)?;
            assert!(
                result.status.success(),
                "{}",
                String::from_utf8_lossy(&result.stderr)
            );
            assert_eq!(cli(db, "run", &args)?.stdout, result.stdout);
            Ok(serde_json::from_slice::<Value>(&result.stdout)?)
        },
    )?;
    assert_eq!(reply.get("is_scripted"), Some(&json!(false)));
    assert_eq!(
        request.pointer("/messages/1/content/ref"),
        Some(&json!("A7:2"))
    );
    assert_eq!(request.get("tools"), Some(&json!(["example.lookup"])));
    Ok(())
}

#[test]
fn one_physical_request_per_attempt() -> Result<()> {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    for (status, data, delay, ttfb, total, expected) in [
        (
            200,
            "data: {\"delta\":\"hi\"}\n\n",
            0,
            500,
            1000,
            "stream_interrupted",
        ),
        (200, "data: {\"delta\":\n\n", 0, 500, 1000, "invalid_json"),
        (429, "", 0, 500, 1000, "429"),
        (200, "", 120, 50, 1000, "ttfb_timeout"),
        (200, "", 120, 500, 50, "total_timeout"),
    ] {
        let request = ModelCallRequest {
            attempt_id: expected.into(),
            content_version: "v1".into(),
            route: "local.http".into(),
            data_region: "local".into(),
            messages: vec![],
            tools: vec![],
            limits: ModelLimits {
                ttfb_ms: ttfb,
                total_ms: total,
                max_output_tokens: 100,
                max_cost_minor: 0,
            },
            request_hash: "test".into(),
        };
        let (result, _) = observe(status, data, delay, |url| {
            let model = HttpSseModel::with_policy(
                url,
                EndpointPolicy {
                    allow_insecure_loopback: true,
                },
            )?;
            Ok(rt.block_on(model.call(request)))
        })?;
        match result {
            ModelCallOutcome::RefusedBeforeSend { code } => {
                assert_eq!(status, 429);
                assert_eq!(code, "429")
            }
            ModelCallOutcome::UncertainAfterSend { cause } => {
                assert_eq!(status, 200);
                assert_eq!(cause, expected)
            }
            _ => return Err("unexpected completion".into()),
        }
    }
    Ok(())
}

#[test]
fn failed_and_unknown_attempts_are_never_resent() -> Result<()> {
    for (status, expected) in [(429, "failed"), (200, "unknown")] {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("bot.db");
        let db = path.to_str().ok_or("db")?;
        observe(status, "data: {\"delta\":\"unfinished\"}\n\n", 0, |url| {
            let args = ["compare", "--http", url];
            let failed = cli(db, "run", &args)?;
            assert!(!failed.status.success());
            let conn = agentools_store_sqlite::conn::open(db)?;
            let state: String = conn
                .query_row(
                    "SELECT state FROM agt_attempts WHERE kind='model'",
                    [],
                    |r| r.get(0),
                )
                .map_err(agentools_store_sqlite::Error::from)?;
            assert_eq!(state, expected);
            // Simulate recovery after expiry, including quarantine of an uncertain send.
            conn.execute_batch(
                "BEGIN IMMEDIATE;
                UPDATE agt_turns SET lease_until='2000-01-01 00:00:00';
                COMMIT;",
            )
            .map_err(agentools_store_sqlite::Error::from)?;
            drop(conn);
            assert!(!cli(db, "run", &args)?.status.success());
            Ok(())
        })?;
    }
    Ok(())
}
