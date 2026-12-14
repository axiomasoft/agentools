//! Golden-replay contract smoke tests S-V1..S-V6 for `agentools-voice-loqum` (P1.3).
//!
//! Runs against `conformance/voice_v1/fake_loqum_gateway.py` (loopback HTTP only;
//! zero Docker or LiveKit dependencies) and exercises all 12 `voice/1` endpoints,
//! playout interval math, SQLite history idempotency, and graceful degradation to
//! text turns when `voice.loqum` (`on_missing = voice_unavailable`) is removed.

use agentools_core::plugin::{PluginManifest, PluginRegistry};
use agentools_voice_loqum::{
    client::{Client, Error},
    playout::{Portion, Word, project},
};
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    env, fs,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    time::{SystemTime, UNIX_EPOCH},
};

type TestResult<T = ()> = Result<T, Box<dyn std::error::Error>>;

struct GatewayProcess {
    origin: String,
    child: Option<Child>,
}

impl Drop for GatewayProcess {
    fn drop(&mut self) {
        if let Some(mut child) = self.child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

fn repo_root() -> TestResult<PathBuf> {
    let manifest_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
    Ok(manifest_dir
        .join("../../..")
        .canonicalize()?)
}

fn start_or_connect_gateway(root: &Path) -> TestResult<GatewayProcess> {
    if let Ok(origin) = env::var("VOICE_FAKE_GATEWAY_URL")
        && !origin.trim().is_empty()
    {
        return Ok(GatewayProcess {
            origin: origin.trim().to_owned(),
            child: None,
        });
    }

    let script = root.join("conformance/voice_v1/fake_loqum_gateway.py");
    let mut child = Command::new("python3")
        .arg(&script)
        .arg("--drop-session-response-once")
        .arg("visit_7")
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()?;

    let stdout = child
        .stdout
        .take()
        .ok_or("failed to capture fake gateway stdout")?;
    let mut reader = BufReader::new(stdout);
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let origin = line.trim().to_owned();
    if origin.is_empty() {
        return Err("fake_loqum_gateway.py failed to print loopback origin".into());
    }

    Ok(GatewayProcess {
        origin,
        child: Some(child),
    })
}

fn temp_dir(prefix: &str) -> TestResult<PathBuf> {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos();
    let dir = env::temp_dir().join(format!("{prefix}_{}_{}", std::process::id(), nanos));
    fs::create_dir_all(&dir)?;
    Ok(dir)
}

fn run_rust_bot(
    root: &Path,
    db_path: &Path,
    trigger_key: &str,
    body: &str,
    spec_path: Option<&Path>,
) -> TestResult<(bool, String, String)> {
    let rust_dir = root.join("rust");
    let mut cmd = Command::new("cargo");
    cmd.current_dir(&rust_dir).args([
        "run",
        "--quiet",
        "-p",
        "agentools-bot",
        "--",
        "run",
        db_path
            .to_str()
            .ok_or("non-utf8 sqlite path")?,
        trigger_key,
        body,
    ]);
    if let Some(spec) = spec_path {
        cmd.arg("--spec")
            .arg(spec.to_str().ok_or("non-utf8 spec path")?);
    }
    let out = cmd.output()?;
    Ok((
        out.status.success(),
        String::from_utf8_lossy(&out.stdout).into_owned(),
        String::from_utf8_lossy(&out.stderr).into_owned(),
    ))
}

fn count_sqlite_turns(db_path: &Path) -> TestResult<i64> {
    let out = Command::new("python3")
        .args([
            "-c",
            "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); print(c.execute('SELECT count(*) FROM agt_turns').fetchone()[0])",
            db_path.to_str().ok_or("non-utf8 sqlite path")?,
        ])
        .output()?;
    if !out.status.success() {
        return Err(format!(
            "sqlite3 inspection failed: {}",
            String::from_utf8_lossy(&out.stderr)
        )
        .into());
    }
    let count: i64 = String::from_utf8_lossy(&out.stdout).trim().parse()?;
    Ok(count)
}

#[test]
fn voice_v1_golden_replay_scenarios_s_v1_through_s_v6() -> TestResult {
    let root = repo_root()?;
    let gw = start_or_connect_gateway(&root)?;
    let client = Client::new(&gw.origin, "proj:local:test-token".to_owned())?;
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;

    let tmp = temp_dir("agt_voice_golden_rs")?;
    let db_path = tmp.join("bot.sqlite");

    let report = rt.block_on(async {
        // =====================================================================
        // S-V1: capabilities_digest pinning + lost POST /v1/sessions recovery
        //       via GET /v1/sessions/by-ref/visit_7 without creating a 2nd room
        // =====================================================================
        let caps = client.capabilities().await?;
        assert_eq!(caps["contract"], "voice-capabilities/1");
        let caps_digest = caps["capabilities_digest"]
            .as_str()
            .ok_or("missing capabilities_digest")?
            .to_owned();
        assert!(caps_digest.starts_with("sha-256:"));

        let create_body = json!({
            "host": { "session_ref": "visit_7" },
            "host_capabilities_digest": caps_digest,
        });
        // First POST /v1/sessions persists session on gateway then drops HTTP response.
        let lost = client.open_session(&create_body).await;
        assert!(
            matches!(lost, Err(Error::Transport(_))),
            "expected transport error on dropped session response, got {lost:?}"
        );

        // Recover via GET /v1/sessions/by-ref/visit_7 (zero 2nd room created).
        let recovered = client.find_session_by_ref("visit_7").await?;
        let session_id = recovered["session_id"]
            .as_str()
            .ok_or("missing session_id")?
            .to_owned();
        assert_eq!(recovered["status"], "open");
        assert_eq!(recovered["rooms_created"], 1);
        assert_eq!(recovered["capabilities_digest"], caps_digest);

        // Idempotent retry of POST /v1/sessions returns same session with rooms_created == 1.
        let retried = client.open_session(&create_body).await?;
        assert_eq!(retried["session_id"], session_id);
        assert_eq!(retried["rooms_created"], 1);

        // =====================================================================
        // S-V2: two-phase live_stream + audio_evidence=not_retained + "да","да"
        //       repeat PUT after finalize -> 200, golden segments_digest,
        //       exactly 1 turn in local SQLite history
        // =====================================================================
        let open_utt_body = json!({
            "mode": "live_stream",
            "binding_key": "bind_7",
            "participant_track": "mic_1",
            "media_epoch": 1,
            "auth_revision": 1,
            "context_revision": 1,
            "open_deadline_at": "2026-12-14T18:00:00Z",
        });
        let opened_utt = client
            .open_utterance(&session_id, "in_7", &open_utt_body)
            .await?;
        assert_eq!(opened_utt["state"], "open");

        let finalize_body = json!({
            "media_epoch": 1,
            "auth_revision": 1,
            "context_revision": 1,
            "audio_evidence": {
                "kind": "not_retained",
                "reason": "no_recording_consent"
            },
            "segments": [
                { "segment_id": "seg_01", "position": 0, "text": "да", "start_ms": 0, "end_ms": 210 },
                { "segment_id": "seg_02", "position": 1, "text": "да", "start_ms": 260, "end_ms": 480 }
            ]
        });
        let finalized_utt = client
            .finalize_utterance(&session_id, "in_7", &finalize_body)
            .await?;
        assert_eq!(finalized_utt["state"], "finalized");
        assert_eq!(finalized_utt["text"], "да да");
        assert_eq!(
            finalized_utt["segments_digest"],
            "sha-256:aea308e9b05f5f897bd34af6e1499514a7eeb9a3b5e78f6251eb734bbbf5c76e"
        );
        assert_eq!(finalized_utt["hash_profile"], "rfc8785-v1");
        assert_eq!(finalized_utt["audio_evidence"]["kind"], "not_retained");

        // Repeat PUT after finalize returns 200 with finalized UtteranceView (never 409/reopen).
        let repeat_put = client
            .open_utterance(&session_id, "in_7", &open_utt_body)
            .await?;
        assert_eq!(repeat_put["state"], "finalized");
        assert_eq!(repeat_put["segments_digest"], finalized_utt["segments_digest"]);

        // Admit finalized utterance into local SQLite bot history twice (idempotent) -> 1 turn!
        let utt_text = finalized_utt["text"].as_str().ok_or("missing text")?;
        let (ok1, out1, err1) = run_rust_bot(&root, &db_path, "in_7", utt_text, None)?;
        assert!(ok1, "first bot turn failed: {err1}");
        let (ok2, out2, err2) = run_rust_bot(&root, &db_path, "in_7", utt_text, None)?;
        assert!(ok2, "idempotent replay turn failed: {err2}");
        assert_eq!(out1, out2);
        let turns_after_s_v2 = count_sqlite_turns(&db_path)?;
        assert_eq!(turns_after_s_v2, 1);

        // =====================================================================
        // S-V3: speak with host_generation_ref -> generation_epoch,
        //       interrupt at 730ms -> revoke.seq < interrupt_ack.seq,
        //       interactive/ack on revoked command -> 409 command_revoked
        // =====================================================================
        let response_hash = format!("sha-256:{}", "a".repeat(64));
        let speak_body = json!({
            "binding_key": "bind_7",
            "speak_key": "spk_7",
            "host_generation_ref": "host_gen_7",
            "media_epoch": 1,
            "response_ref": "resp_7",
            "response_version": 1,
            "response_hash": response_hash,
            "display_text": "Сравни ½ и ⅓ 🔎",
            "spoken_text": "Сравни ½ и ⅓ 🔎",
        });
        let speak_res = client.speak(&session_id, &speak_body).await?;
        assert_eq!(speak_res["host_generation_ref"], "host_gen_7");
        let gen_epoch = speak_res["generation_epoch"]
            .as_u64()
            .ok_or("missing generation_epoch")?;
        assert_eq!(gen_epoch, 1);

        // Recover speak via GET /voice/speak/{speak_key}
        let found_speak = client.find_speak(&session_id, "spk_7").await?;
        assert_eq!(found_speak["host_generation_ref"], "host_gen_7");
        assert_eq!(found_speak["generation_epoch"], gen_epoch);
        let cmd_id = found_speak["interactive_commands"][0]["command_id"]
            .as_str()
            .ok_or("missing interactive command_id")?
            .to_owned();

        // Interrupt at 730 ms -> revoke.seq < interrupt_ack.seq
        let interrupt_res = client
            .interrupt(
                &session_id,
                &json!({
                    "generation_epoch": gen_epoch,
                    "media_epoch": 1,
                    "reason": "barge_in",
                    "interrupted_at_ms": 730,
                }),
            )
            .await?;
        let revoke_seq = interrupt_res["revoke_events"][0]["seq"]
            .as_u64()
            .ok_or("missing revoke seq")?;
        let interrupt_ack_seq = interrupt_res["interrupt_ack_seq"]
            .as_u64()
            .ok_or("missing interrupt_ack_seq")?;
        assert!(
            revoke_seq < interrupt_ack_seq,
            "expected revoke.seq ({revoke_seq}) < interrupt_ack.seq ({interrupt_ack_seq})"
        );
        assert_eq!(interrupt_res["host_generation_ref"], "host_gen_7");

        // Subsequent interactive/ack on revoked command -> 409 command_revoked
        let ack_err = client
            .acknowledge_interactive_command(
                &session_id,
                &json!({
                    "command_id": cmd_id,
                    "command_revision": 1,
                    "generation_epoch": gen_epoch,
                    "observed_through_seq": 9,
                    "ack_key": "ack_7",
                    "participant_identity": "participant_1",
                    "status": "applied",
                }),
            )
            .await;
        let (ack_status, ack_error_code) = match ack_err {
            Err(Error::Gateway { status, body }) => (
                status.as_u16(),
                body["error"].as_str().unwrap_or_default().to_owned(),
            ),
            other => {
                return Err(format!("expected 409 command_revoked, got {other:?}").into());
            }
        };
        assert_eq!(ack_status, 409);
        assert_eq!(ack_error_code, "command_revoked");

        // =====================================================================
        // S-V4: missed event 42 between 41 and 43 -> /events?after_seq=41
        //       returns snapshot 48 + tombstone 42 -> drop <= 48, apply 49
        // =====================================================================
        // Client subscribed to live stream before snapshot request and buffered [43, 47, 48, 49].
        let live_buffer: Vec<u64> = vec![43, 47, 48, 49];
        let snap = client.pull_events(&session_id, 41).await?;
        let snapshot_seq = snap["snapshot_seq"]
            .as_u64()
            .ok_or("missing snapshot_seq")?;
        assert_eq!(snapshot_seq, 48);
        let tombstones = snap["tombstones"]
            .as_array()
            .ok_or("missing tombstones")?;
        let tombstone_42_present = tombstones
            .iter()
            .any(|t| t["revoked_at_seq"] == 42 && t["command_id"] == "cmd_42");
        assert!(tombstone_42_present, "tombstone for seq 42 must be present");
        let unknown_closure_normalized = tombstones
            .iter()
            .find(|t| t["command_id"] == "cmd_future_46")
            .and_then(|t| t["closure_reason"].as_str())
            .ok_or("missing normalized closure_reason")?
            .to_owned();
        assert_eq!(unknown_closure_normalized, "terminal_unknown");

        let dropped_buffered: Vec<u64> = live_buffer
            .iter()
            .copied()
            .filter(|seq| *seq <= snapshot_seq)
            .collect();
        let applied_after_snapshot: Vec<u64> = live_buffer
            .iter()
            .copied()
            .filter(|seq| *seq > snapshot_seq)
            .collect();
        assert_eq!(dropped_buffered, vec![43, 47, 48]);
        assert_eq!(applied_after_snapshot, vec![49]);
        let next_batch = client.pull_events(&session_id, snapshot_seq).await?;
        assert_eq!(next_batch["events"][0]["seq"], 49);

        // Close session and verify S-V1 closed-session recovery + final UsageReceipt
        let closed = client
            .close_session(&session_id, &json!({ "reason": "session_closed" }))
            .await?;
        assert_eq!(closed["status"], "closed");
        let recovered_closed = client.find_session_by_ref("visit_7").await?;
        assert_eq!(recovered_closed["session_id"], session_id);
        assert_eq!(recovered_closed["status"], "closed");
        assert_eq!(recovered_closed["request_digest"], recovered["request_digest"]);

        let usage = client.read_usage_receipt(&session_id, "att_1").await?;
        assert_eq!(usage["status"], "final");
        assert_eq!(usage["audio_input_ms"], 480);
        assert_eq!(usage["audio_output_ms"], 730);
        assert_eq!(usage["stt_chars"], 5);
        assert_eq!(usage["tts_chars"], 14);

        // =====================================================================
        // S-V5: playout interval math [0,200), [500,730), [0,200) at 730ms
        //       -> 430 / 200 / 300 / 470 (and null for unknown streaming length)
        // =====================================================================
        let portions = vec![
            Portion { start: 0, end: 200 },
            Portion { start: 500, end: 730 },
            Portion { start: 0, end: 200 },
        ];
        let words = vec![
            Word {
                word: "Сравни".to_owned(),
                timing: Portion { start: 0, end: 190 },
            },
            Word {
                word: "одну".to_owned(),
                timing: Portion { start: 210, end: 490 },
            },
            Word {
                word: "вторую".to_owned(),
                timing: Portion { start: 510, end: 720 },
            },
        ];
        let known_without_map = project(&portions, 730, Some(1200), None);
        assert_eq!(known_without_map.union_played_ms, 430);
        assert_eq!(known_without_map.contiguous_prefix_ms, 200);
        assert_eq!(known_without_map.unknown_gap_ms, 300);
        assert_eq!(known_without_map.unplayed_tail_ms, Some(470));
        assert_eq!(known_without_map.heard_transcript, None);
        assert_eq!(known_without_map.heard_certainty, "unknown");

        let known_with_map = project(&portions, 730, Some(1200), Some(&words));
        assert_eq!(known_with_map.heard_transcript.as_deref(), Some("Сравни"));
        assert_eq!(known_with_map.heard_certainty, "confirmed_prefix");
        let possibly_words: Vec<String> = known_with_map
            .possibly_heard
            .iter()
            .map(|w| w.word.word.clone())
            .collect();
        assert_eq!(possibly_words, vec!["вторую".to_owned()]);

        let unknown_dur = project(&portions, 730, None, None);
        assert_eq!(unknown_dur.union_played_ms, 430);
        assert_eq!(unknown_dur.contiguous_prefix_ms, 200);
        assert_eq!(unknown_dur.unknown_gap_ms, 300);
        assert_eq!(unknown_dur.unplayed_tail_ms, None);

        // =====================================================================
        // S-V6: removing/disabling voice.loqum (on_missing = voice_unavailable)
        //       leaves the next text turn in the same conversation working!
        // =====================================================================
        let voice_manifest: PluginManifest = serde_json::from_value(json!({
            "schema_version": "agentools.plugin_manifest.v1",
            "id": "voice.loqum",
            "version": "1.0.0",
            "contract": "voice/1",
            "execution_boundary": "oci_http_sidecar",
            "provides": ["voice_session"],
            "requires": [],
            "optional": [],
            "scope": "session",
            "on_missing": "voice_unavailable"
        }))?;
        voice_manifest
            .validate()
            .map_err(|e| format!("voice.loqum manifest invalid: {e}"))?;
        assert_eq!(voice_manifest.on_missing, "voice_unavailable");

        // Seal registry without voice.loqum -> resolve("voice/1") degrades cleanly to Ok(None).
        let registry_without_voice =
            PluginRegistry::validate_and_seal(vec![], &BTreeMap::new())
                .map_err(|e| format!("registry seal failed: {e}"))?;
        let voice_removed_degrades = matches!(registry_without_voice.resolve("voice/1"), Ok(None));
        assert!(voice_removed_degrades);

        // Next text turn in the EXACT same SQLite DB & conversation succeeds without voice!
        let (text_ok, text_out, text_err) = run_rust_bot(
            &root,
            &db_path,
            "text_8",
            "следующий текстовый ход",
            None,
        )?;
        assert!(text_ok, "text turn after voice removal failed: {text_err}");
        let text_reply: Value = serde_json::from_str(text_out.trim())?;
        assert_eq!(text_reply["outcome"]["status"], "completed");
        let turns_after_s_v6 = count_sqlite_turns(&db_path)?;
        assert_eq!(turns_after_s_v6, 2);

        Ok::<Value, Box<dyn std::error::Error>>(json!({
            "s_v1": {
                "capabilities_digest": caps_digest,
                "recovered_session_id": session_id,
                "recovered_status": recovered["status"],
                "rooms_created": recovered["rooms_created"],
                "closed_session_still_found": true,
                "closed_status": recovered_closed["status"],
            },
            "s_v2": {
                "utterance_state": finalized_utt["state"],
                "repeat_put_state": repeat_put["state"],
                "text": finalized_utt["text"],
                "segments_digest": finalized_utt["segments_digest"],
                "hash_profile": finalized_utt["hash_profile"],
                "audio_evidence_kind": finalized_utt["audio_evidence"]["kind"],
                "sqlite_turns_count": turns_after_s_v2,
            },
            "s_v3": {
                "host_generation_ref": speak_res["host_generation_ref"],
                "generation_epoch": gen_epoch,
                "find_speak_matches": found_speak["host_generation_ref"] == "host_gen_7" && found_speak["generation_epoch"] == gen_epoch,
                "revoke_seq": revoke_seq,
                "interrupt_ack_seq": interrupt_ack_seq,
                "revoke_before_ack": revoke_seq < interrupt_ack_seq,
                "ack_revoked_status": ack_status,
                "ack_revoked_error": ack_error_code,
            },
            "s_v4": {
                "snapshot_seq": snapshot_seq,
                "tombstone_42_present": tombstone_42_present,
                "unknown_closure_normalized": unknown_closure_normalized,
                "dropped_buffered_seqs": dropped_buffered,
                "applied_next_seq": applied_after_snapshot[0],
            },
            "s_v5": {
                "known_duration": {
                    "union_played_ms": known_without_map.union_played_ms,
                    "contiguous_prefix_ms": known_without_map.contiguous_prefix_ms,
                    "unknown_gap_ms": known_without_map.unknown_gap_ms,
                    "unplayed_tail_ms": known_without_map.unplayed_tail_ms,
                    "without_map_transcript": known_without_map.heard_transcript,
                    "without_map_certainty": known_without_map.heard_certainty,
                    "with_map_transcript": known_with_map.heard_transcript,
                    "with_map_certainty": known_with_map.heard_certainty,
                    "possibly_heard_words": possibly_words,
                },
                "unknown_duration": {
                    "union_played_ms": unknown_dur.union_played_ms,
                    "contiguous_prefix_ms": unknown_dur.contiguous_prefix_ms,
                    "unknown_gap_ms": unknown_dur.unknown_gap_ms,
                    "unplayed_tail_ms": unknown_dur.unplayed_tail_ms,
                },
            },
            "s_v6": {
                "missing_voice_policy": voice_manifest.on_missing,
                "voice_removed_degrades_to_text": voice_removed_degrades,
                "next_text_turn_succeeded": text_ok,
                "sqlite_turns_after_text_turn": turns_after_s_v6,
            },
            "usage_receipt": {
                "status": usage["status"],
                "audio_input_ms": usage["audio_input_ms"],
                "audio_output_ms": usage["audio_output_ms"],
                "stt_chars": usage["stt_chars"],
                "tts_chars": usage["tts_chars"],
            },
        }))
    })?;

    if let Ok(report_path) = env::var("VOICE_GOLDEN_REPORT_PATH")
        && !report_path.trim().is_empty()
    {
        fs::write(report_path, serde_json::to_string_pretty(&report)?)?;
    }

    let _ = fs::remove_dir_all(&tmp);
    Ok(())
}
