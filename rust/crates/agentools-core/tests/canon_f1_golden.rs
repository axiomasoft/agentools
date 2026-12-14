//! Shared F1 vectors are external to this repository. Set AGENTOOLS_F1_VECTORS
//! to override discovery under the host's projects directory.
use agentools_core::{
    hash::{self, CanonProfile::*, HashError},
    jcs::{self, Legacy202609Canonicalizer},
};
use serde_json::{Value, json};
use std::{env, fs, path::PathBuf};

fn vectors() -> Result<Value, Box<dyn std::error::Error>> {
    let path = if let Some(path) = env::var_os("AGENTOOLS_F1_VECTORS") {
        PathBuf::from(path)
    } else {
        let dir = PathBuf::from(env::var("HOME")?).join("projects");
        fs::read_dir(dir)?
            .flatten()
            .map(|p| {
                p.path().join(
                    "plans/MASTER-PLAN/examples/golden-vectors/canon-2026-09-vs-v1.vectors.json",
                )
            })
            .find(|p| p.is_file())
            .ok_or("set AGENTOOLS_F1_VECTORS")?
    };
    Ok(jcs::parse(&fs::read_to_string(path)?)?)
}

#[test]
fn f1_twenty_vectors() -> Result<(), Box<dyn std::error::Error>> {
    let fixture = vectors()?;
    assert_eq!(fixture["hash_domain_v1"], hash::HASH_DOMAIN_V1);
    let mut ids = Vec::new();
    for row in fixture["value_vectors"]
        .as_array()
        .ok_or("missing values")?
    {
        ids.push(row["id"].clone());
        let input = &row["input"];
        let current = jcs::canonicalize(input)?;
        let legacy = Legacy202609Canonicalizer::canonicalize(input)?;
        assert_eq!(current, row["expected_jcs_v1"], "{}", row["id"]);
        assert_eq!(legacy, row["expected_jcs_2026_09"], "{}", row["id"]);
        assert_eq!(current != legacy, row["differs_between_profiles"]);
        let receipt = hash::hash_v1("t", "canon", input)?;
        let bytes = format!(
            r#"{{"domain":"canon","hash_domain":"{}","payload":{},"tenant_id":"t"}}"#,
            fixture["hash_domain_v1"].as_str().ok_or("tag")?,
            current
        );
        assert_eq!(receipt, hash::digest(bytes));
        let old = hash::digest(format!(
            r#"{{"domain":"canon","payload":{legacy},"revision":"platform/v1","tenant_id":"t"}}"#
        ));
        assert_ne!(receipt, old);
        assert_eq!(
            hash::verify_stored(Rfc8785V1, &receipt, "t", "canon", input, None, None),
            Ok(Rfc8785V1)
        );
        assert_eq!(
            hash::verify_stored(Legacy202609Escaped, &old, "t", "canon", input, None, None),
            Ok(Legacy202609Escaped)
        );
        assert_eq!(
            hash::verify_stored(Rfc8785V1, &old, "t", "canon", input, None, None),
            Err(HashError::Mismatch)
        );
    }
    for row in fixture["number_and_rejection_vectors"]
        .as_array()
        .ok_or("missing errors")?
    {
        ids.push(row["id"].clone());
        let result = if let Some(raw) = row["raw_json"].as_str() {
            jcs::canonicalize_json(raw).map_err(|e| e.to_string())
        } else {
            let profile = serde_json::from_value(row["stored_profile"].clone())?;
            let payload = &row["input"];
            hash::verify_stored(
                profile,
                &hash::hash_v1("t", "canon", payload)?,
                "t",
                "canon",
                payload,
                None,
                None,
            )
            .map(|_| String::new())
            .map_err(|e| e.to_string())
        };
        match result {
            Ok(s) => {
                assert!(row["expect_error"].is_null());
                assert_eq!(s, row["expected_jcs_v1"])
            }
            Err(e) => assert_eq!(e, row["expect_error"], "{}", row["id"]),
        }
    }
    assert_eq!(
        ids,
        (1..=20)
            .map(|i| json!(format!("JCS-{i:02}")))
            .collect::<Vec<_>>()
    );
    Ok(())
}

#[test]
fn untagged_raw_and_pinned_profiles() -> Result<(), HashError> {
    for v in [json!({}), json!([]), json!({"0":"a"})] {
        let bytes = jcs::canonicalize(&v)?;
        let h = hash::digest(&bytes);
        assert_eq!(
            hash::verify_stored(Legacy202609Untagged, &h, "t", "canon", &v, None, None),
            Err(HashError::ReconciliationRequired)
        );
        assert_eq!(
            hash::verify_stored(
                Legacy202609Untagged,
                &h,
                "t",
                "canon",
                &v,
                Some(bytes.as_bytes()),
                None
            )?,
            Legacy202609Untagged
        );
    }
    let v = json!({"name":"value"});
    let h = hash::hash_v1("t", "canon", &v)?;
    assert_eq!(
        hash::verify_stored(Legacy202609Untagged, &h, "t", "canon", &v, None, None)?,
        Rfc8785V1
    );
    assert_eq!(
        hash::verify_stored(
            Legacy202609Untagged,
            &h,
            "t",
            "canon",
            &v,
            None,
            Some(Legacy202609Escaped)
        ),
        Err(HashError::Mismatch)
    );
    Ok(())
}

#[test]
fn strict_boundaries() -> Result<(), jcs::Error> {
    for n in [512, 513] {
        let raw = format!("{}0{}", "[".repeat(n), "]".repeat(n));
        if n == 512 {
            assert_eq!(jcs::canonicalize_json(&raw)?, raw)
        } else {
            assert_eq!(jcs::parse(&raw), Err(jcs::Error::Depth))
        }
    }
    assert_eq!(
        jcs::canonicalize_json(r#"{"x":0,"\u0078":1}"#),
        Err(jcs::Error::Duplicate)
    );
    assert_eq!(
        jcs::canonicalize_json(r#""\udc00""#),
        Err(jcs::Error::Surrogate)
    );
    assert_eq!(
        jcs::canonicalize_json("[1e-7,1e-6,1e20,1e21,5e-324]")?,
        "[1e-7,0.000001,100000000000000000000,1e+21,5e-324]"
    );
    Ok(())
}

fn read_descriptor() -> Result<Value, Box<dyn std::error::Error>> {
    let example = include_str!("../../../../spec/v1/02_tool-contract-profile.md")
        .split_once("// example: tool-descriptor.json\n")
        .and_then(|(_, tail)| tail.split_once("\n```"))
        .ok_or("missing TLP example 1")?
        .0;
    Ok(jcs::parse(example)?)
}

#[test]
fn tlp_digest_matches_php() -> Result<(), Box<dyn std::error::Error>> {
    use agentools_core::tool::{ToolDescriptor, descriptor_digest};
    let mut tool: ToolDescriptor = serde_json::from_value(read_descriptor()?)?;
    let expected = "sha-256:b7776c3ef4e1cf6a0c011649c44fdb4456e992979f7f0dfb66c605f18f3d6976";
    assert_eq!(descriptor_digest(&tool)?, expected);
    tool.title = None;
    tool.annotations.open_world_hint = true;
    tool.meta.other.insert("other".into(), json!(true));
    assert_eq!(descriptor_digest(&tool)?, expected);
    tool.output_schema = None;
    assert_eq!(
        descriptor_digest(&tool)?,
        "sha-256:ffe40d8586d96bf4e52c82aba6dc03bf5c5c12a378f42fde4c47c9ead371e0d0"
    );
    tool.meta.action.extra.insert("vendor".into(), json!(42));
    let before = descriptor_digest(&tool)?;
    tool.meta.action.extra.insert("vendor".into(), json!(43));
    assert_ne!(before, descriptor_digest(&tool)?);
    Ok(())
}

#[test]
fn tlp_wire_shape_and_effect_matrix() -> Result<(), Box<dyn std::error::Error>> {
    use agentools_core::tool::ToolDescriptor;
    let original = read_descriptor()?;
    let mut bad = original.clone();
    bad["annotations"]
        .as_object_mut()
        .ok_or("annotations")?
        .remove("openWorldHint");
    assert!(serde_json::from_value::<ToolDescriptor>(bad).is_err());
    for (field, value) in [
        ("side_effect", json!("read")),
        ("_meta", json!({})),
        ("outputSchema", Value::Null),
    ] {
        let mut bad = original.clone();
        bad[field] = value;
        assert!(serde_json::from_value::<ToolDescriptor>(bad).is_err());
    }
    let mut tool: ToolDescriptor = serde_json::from_value(original.clone())?;
    for name in [
        "foo",
        "a.b_c",
        "a__b",
        "_a",
        "a_",
        "1_b",
        &format!("a_{}", "b".repeat(63)),
    ] {
        tool.name = name.into();
        assert!(tool.validate().is_err());
    }
    tool.name = "a_1".into();
    tool.description = "Purpose: just one line".into();
    assert!(tool.validate().is_err());
    for (effect, read, destructive, gate) in [
        ("read", true, false, false),
        ("draft", false, false, false),
        ("write", false, false, true),
        ("irreversible", false, true, true),
    ] {
        let mut wire = original.clone();
        wire["_meta"]["dev.agentools/action"]["side_effect"] = json!(effect);
        wire["annotations"]["readOnlyHint"] = json!(read);
        wire["annotations"]["destructiveHint"] = json!(destructive);
        let mut tool: ToolDescriptor = serde_json::from_value(wire)?;
        tool.validate()?;
        assert_eq!(tool.meta.action.requires_confirmation(), gate);
        tool.meta.action.confirmation = Some("none".into());
        assert_eq!(tool.validate().is_err(), gate);
        tool.meta.action.confirmation = None;
        tool.annotations.destructive_hint = !destructive;
        assert_eq!(tool.validate(), Err("inconsistent_annotations"));
    }
    Ok(())
}

#[test]
fn golden_transport_depth_and_domain_arguments() -> Result<(), Box<dyn std::error::Error>> {
    let deep = format!("{}0{}", "[".repeat(512), "]".repeat(512));
    let msg = jcs::parse_envelope(&format!(r#"{{"input":{deep}}}"#))?;
    assert_eq!(jcs::canonicalize(&msg["input"])?, deep);
    assert_eq!(
        jcs::parse_envelope(&format!(r#"{{"input":[{deep}]}}"#)),
        Err(jcs::Error::Depth)
    );
    let args = json!({"_meta": {}, "confirmation_token": "outside", "args":{"_meta": {}, "confirmation_token": "inside"}});
    assert_eq!(
        hash::arguments_fingerprint(&args)?,
        hash::digest(r#"{"args":{"_meta":{},"confirmation_token":"inside"}}"#)
    );
    Ok(())
}

#[test]
fn published_golden_bytes() -> Result<(), Box<dyn std::error::Error>> {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../fixtures/v1/golden");
    for group in ["jcs", "idempotency"] {
        let mut checked = 0;
        for entry in fs::read_dir(root.join(group))? {
            let entry = entry?;
            let name = entry.file_name();
            let Some(stem) = name.to_str().and_then(|s| s.strip_suffix(".golden.txt")) else {
                continue;
            };
            let input = entry.path().with_file_name(format!("{stem}.input.json"));
            let value = jcs::parse(&fs::read_to_string(input)?)?;
            let computed = if group == "idempotency" {
                hash::arguments_fingerprint(&value)?
            } else {
                jcs::canonicalize(&value)?
            };
            assert_eq!(computed + "\n", fs::read_to_string(entry.path())?, "{stem}");
            checked += 1;
        }
        assert!(checked > 0, "missing {group} goldens");
    }
    Ok(())
}
