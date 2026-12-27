//! Shared F1 vectors vendored under `fixtures/golden/jcs/`. Set
//! `AGENTOOLS_F1_VECTORS` to override the fixture path.
use agentools_core::{
    hash::{self, CanonProfile::*, HashError},
    jcs::{self, Legacy202609Canonicalizer},
    tool::{ToolDescriptor, ToolError, descriptor_digest},
};
use serde_json::{Value, json};
use std::{env, fs, path::PathBuf};

fn vectors() -> Result<Value, Box<dyn std::error::Error>> {
    let path = if let Some(path) = env::var_os("AGENTOOLS_F1_VECTORS") {
        PathBuf::from(path)
    } else {
        PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../../fixtures/golden/jcs/canon-2026-09-vs-v1.vectors.json")
    };
    Ok(jcs::parse(&fs::read_to_string(path)?)?)
}

fn field<'a>(value: &'a Value, key: &str) -> Result<&'a Value, Box<dyn std::error::Error>> {
    value
        .get(key)
        .ok_or_else(|| format!("missing field {key}").into())
}

#[test]
fn f1_twenty_vectors() -> Result<(), Box<dyn std::error::Error>> {
    let fixture = vectors()?;
    let domain_tag = field(&fixture, "hash_domain_v1")?.as_str().ok_or("tag")?;
    assert_eq!(domain_tag, hash::HASH_DOMAIN_V1);
    let mut ids = Vec::new();
    for row in field(&fixture, "value_vectors")?
        .as_array()
        .ok_or("missing values")?
    {
        let id = field(row, "id")?;
        ids.push(id.clone());
        let input = field(row, "input")?;
        let current = jcs::canonicalize(input)?;
        let legacy = Legacy202609Canonicalizer::canonicalize(input)?;
        assert_eq!(current, *field(row, "expected_jcs_v1")?, "{id}");
        assert_eq!(legacy, *field(row, "expected_jcs_2026_09")?, "{id}");
        assert_eq!(
            current != legacy,
            field(row, "differs_between_profiles")?.as_bool() == Some(true)
        );
        let receipt = hash::hash_v1("t", "canon", input)?;
        let bytes = format!(
            r#"{{"domain":"canon","hash_domain":"{domain_tag}","payload":{current},"tenant_id":"t"}}"#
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
    for row in field(&fixture, "number_and_rejection_vectors")?
        .as_array()
        .ok_or("missing errors")?
    {
        let id = field(row, "id")?;
        ids.push(id.clone());
        let result = if let Some(raw) = row.get("raw_json").and_then(Value::as_str) {
            jcs::canonicalize_json(raw).map_err(|e| e.to_string())
        } else {
            let profile = serde_json::from_value(field(row, "stored_profile")?.clone())?;
            let payload = field(row, "input")?;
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
                assert!(row.get("expect_error").is_none_or(Value::is_null));
                assert_eq!(s, *field(row, "expected_jcs_v1")?);
            }
            Err(e) => assert_eq!(e, *field(row, "expect_error")?, "{id}"),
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
    let original = read_descriptor()?;
    let mut bad = original.clone();
    bad.get_mut("annotations")
        .and_then(Value::as_object_mut)
        .ok_or("annotations")?
        .remove("openWorldHint");
    assert!(serde_json::from_value::<ToolDescriptor>(bad).is_err());
    for (name, value) in [
        ("side_effect", json!("read")),
        ("_meta", json!({})),
        ("outputSchema", Value::Null),
    ] {
        let mut bad = original.clone();
        bad.as_object_mut()
            .ok_or("root object")?
            .insert(name.into(), value);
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
        wire.get_mut("_meta")
            .and_then(|v| v.get_mut("dev.agentools/action"))
            .and_then(Value::as_object_mut)
            .ok_or("action")?
            .insert("side_effect".into(), json!(effect));
        let ann = wire
            .get_mut("annotations")
            .and_then(Value::as_object_mut)
            .ok_or("annotations")?;
        ann.insert("readOnlyHint".into(), json!(read));
        ann.insert("destructiveHint".into(), json!(destructive));
        let mut tool: ToolDescriptor = serde_json::from_value(wire)?;
        tool.validate()?;
        assert_eq!(tool.meta.action.requires_confirmation(), gate);
        tool.meta.action.confirmation = Some("none".into());
        assert_eq!(tool.validate().is_err(), gate);
        tool.meta.action.confirmation = None;
        tool.annotations.destructive_hint = !destructive;
        assert_eq!(tool.validate(), Err(ToolError::InconsistentAnnotations));
    }
    Ok(())
}

#[test]
fn golden_transport_depth_and_domain_arguments() -> Result<(), Box<dyn std::error::Error>> {
    let deep = format!("{}0{}", "[".repeat(512), "]".repeat(512));
    let msg = jcs::parse_envelope(&format!(r#"{{"input":{deep}}}"#))?;
    assert_eq!(jcs::canonicalize(field(&msg, "input")?)?, deep);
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
