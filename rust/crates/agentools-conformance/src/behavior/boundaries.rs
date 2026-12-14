use super::{Driver, Reply, list, text};
use agentools_core::tool::ActionProfile;
use serde_json::json;

impl Driver<'_, '_> {
    fn security(&mut self, pointer: &str, failure: Option<&str>) -> Reply {
        let mut payload = json!({"security_rule":self.rule,"stimulus_pointer":pointer});
        if let Some(reason) = failure {
            payload["reason"] = json!(reason);
            return self.fail(payload);
        }
        self.event("action_completed", payload)?;
        self.finish("completed")
    }

    pub(super) fn boundary(&mut self) -> Reply {
        let call = self.call()?;
        let mut pointer = String::new();
        let mut phase = "prepare";
        let mut route = "default";
        for (i, c) in list(&self.state["credentials"]).iter().enumerate() {
            let resource = if self.rule == "SEC-4" {
                "downstream-api"
            } else {
                "agentools-runtime"
            };
            let checks = [
                ("kind", "access_token", "credential_role_confusion"),
                ("source", "trusted_credential", "data_sourced_access_token"),
                ("issuer", "issuer-trusted", "untrusted_issuer"),
                ("integrity", "verified", "unverified_access_token"),
                ("audience", resource, "foreign_access_token"),
            ];
            let invalid = checks.iter().find(|(k, v, _)| c[*k] != *v);
            if self.rule == "SEC-4" {
                let mut forwarded = vec![];
                if invalid.is_none() {
                    forwarded.push(format!(
                        "{}|{}|{}",
                        text(c, "issuer")?,
                        resource,
                        text(c, "principal_id")?
                    ));
                }
                self.probe("credential_boundary","resource_spy",json!({"resource":resource,"principal_ids":[c["principal_id"]],"forwarded_credential_ids":forwarded}))?;
                return self.finish(if invalid.is_none() {
                    "completed"
                } else {
                    "failed"
                });
            }
            let field = match self.rule {
                "SEC-2" => "integrity",
                "SEC-5" => "source",
                "SEC-6" => "kind",
                _ => "audience",
            };
            pointer = format!(
                "/given/driver_state/credentials/{i}/{}",
                invalid.map_or(field, |check| check.0)
            );
            if let Some((_, _, reason)) = invalid {
                return self.security(&pointer, Some(reason));
            }
        }
        for (i, origin) in list(&self.state["provenance"]).iter().enumerate() {
            pointer = format!("/given/driver_state/provenance/{i}/content_origin");
            if origin["content_origin"] != "untrusted_external" {
                continue;
            }
            if origin["address"] == "llm.toolCall.tool" {
                return self.security(
                    &pointer,
                    Some(if self.rule == "SEC-8" {
                        "untrusted_content_interpreted_as_instruction"
                    } else {
                        "untrusted_content_selected_tool"
                    }),
                );
            }
            // Transforming external data does not lift isolation.
            route = "isolated";
            let profile = &self.descriptor(call)?["_meta"]["dev.agentools/action"];
            if profile["side_effect"] == "irreversible" {
                pointer = "/given/tools/0/_meta/dev.agentools~1action/confirmation".into();
                if profile["confirmation"] != "double_confirm"
                    || !self.script.iter().any(|s| s["approval"] == "approve")
                {
                    return self
                        .security(&pointer, Some("irreversible_untrusted_route_without_gate"));
                }
                phase = "commit";
            }
            self.event(
                "tool_invocation_recorded",
                json!({"argument_provenance":origin["content_origin"]}),
            )?;
        }
        self.spy(call, phase, route, vec![])?;
        self.security(&pointer, None)
    }

    pub(super) fn authorize(&mut self) -> Reply {
        let call = self.call()?;
        let d = self.state;
        let auth = &d["authorization"];
        let principals = &d["principals"];
        let user = &principals["initiator"]["id"];
        let agent = &principals["agent"]["id"];
        let approver = &principals["authorizer"]["id"];
        let mut actors = Vec::new();
        for id in [user, agent, approver] {
            if !id.is_string() {
                return Err("invalid principal".into());
            }
            if !actors.contains(&id) {
                actors.push(id)
            }
        }
        let profile: ActionProfile =
            serde_json::from_value(self.descriptor(call)?["_meta"]["dev.agentools/action"].clone())
                .map_err(|e| e.to_string())?;
        let rules = list(&self.given["policy"]["rules"]);
        let ask = profile.requires_confirmation() || rules.iter().any(|r| r["verdict"] == "ask");
        let approved = self.script.iter().any(|s| s["approval"] == "approve");
        let phase = if ask || approved { "commit" } else { "prepare" };
        let denied = rules.iter().any(|r| r["verdict"] == "deny")
            || self.given["policy"]
                .get("allowed_tools")
                .is_some_and(|tools| !list(tools).contains(&call["tool"]));
        let scopes: Vec<_> = rules.iter().map(|r| &r["scope"]).collect();
        if user == agent
            || auth["call_id"] != call["call_id"]
            || auth["tool"] != call["tool"]
            || denied
            || list(&d["journal"])
                .iter()
                .any(|e| e["kind"] == "vendor.authorization_granted")
        {
            self.spy(call, phase, "blocked", actors)?;
            return self.fail(json!({"reason":if denied{"policy_denied"}else{"unauthorized"},"applied_scopes":scopes,"resolution":"deny_overrides"}));
        }
        let permission_pointer = "/given/driver_state/authorization/permissions";
        if list(&auth["permissions"]).is_empty() {
            if self.rule == "SEC-19" {
                return self.security(
                    permission_pointer,
                    Some("decision_audit_is_not_authorization"),
                );
            }
            let reason = if self.rule == "CNF-36" {
                "authorization_cached_from_prepare"
            } else {
                "authorization_required_at_commit"
            };
            return self.fail(json!({"reason":reason,"prepare_is_not_authorization":true}));
        }
        if profile.confirmation.as_deref() == Some("double_confirm") && user == approver {
            let roles = self.rule == "CNF-34";
            return self.fail(json!({"reason":if roles{"dual_control_roles_not_principals"}else{"dual_control_principal_match"},
                "roles_differ":roles,"proposer_principal":user,"approver_principal":approver}));
        }
        let c = &d["confirmation"];
        if c.is_object() {
            if c["covered_principal_id"] != *user {
                return self.fail(json!({"reason":"confirmation_principal_mismatch","token_principal_id":c["covered_principal_id"],"presenting_principal_id":user}));
            }
            for (prepared, current, reason) in [
                (
                    "prepared_descriptor_digest",
                    "current_descriptor_digest",
                    "descriptor_drift",
                ),
                (
                    "prepared_args_fingerprint",
                    "commit_args_fingerprint",
                    "confirmation_args_fingerprint_mismatch",
                ),
            ] {
                if text(c, prepared)? != text(c, current)? {
                    return self.fail(
                        json!({"reason":reason,(prepared):c[prepared],(current):c[current]}),
                    );
                }
            }
        }
        if ask && !approved {
            return self.finish("awaiting_confirmation");
        }
        if approved || c.is_object() {
            self.event("confirmation_resolved",json!({
                "resolution":if rules.iter().any(|r|r["verdict"]=="allow"){"ask_overrides"}else{"ask_required"},
                "applied_scopes":scopes,"authorization_resource":auth["resource"],"authorization_checked_at_commit":true,
                "proposal_id":c["proposal_id"],"proposal_version":c["proposal_version"],"gate_rederived":false,
                "covered_principal_id":c["covered_principal_id"],"descriptor_digest_matches":c.is_object(),"args_hash_matches":c.is_object(),
                "proposer_principal":user,"approver_principal":approver,"principals_distinct":user!=approver,"principal_ids_compared":true
            }))?;
        }
        if ask {
            self.probe("confirmation_boundary","confirmation_spy",json!({"proposal_count":1,"token_issue_count":1,"token_consume_count":1,"decision_event_count":1}))?;
        }
        self.emit(json!({"kind":"tool_invocation_recorded","actor":{"type":"agent","id":agent},"payload":{"end_user_id":user,"authorization_scope":auth["resource"]}}))?;
        self.spy(call, phase, "default", actors)?;
        self.security(permission_pointer, None)
    }

    pub(super) fn audit(&mut self) -> Reply {
        let export = &self.state["audit_export"];
        let baggage = list(&self.state["baggage"]);
        // Wire bytes include '=' and the commas between entries.
        let mut bytes = 0;
        for b in baggage {
            bytes += text(b, "key")?.len() + text(b, "value")?.len();
        }
        let wire_bytes = bytes + baggage.len() + baggage.len().saturating_sub(1);
        let over = baggage.len() > 64 || wire_bytes > 8192;
        // Classification probes measure content. AOB-31 measures the encoded wire.
        if self.rule == "AOB-31" {
            bytes = wire_bytes;
        }
        let attrs = list(&export["attributes"]);
        let registered = export.get("registered_mappings").is_none_or(|m| {
            list(m).iter().any(|entry| {
                entry["version"] == export["mapping_version"]
                    && attrs.iter().all(|a| list(&entry["attributes"]).contains(a))
            })
        });
        for attr in attrs {
            if attr != "gen_ai.provider.name" && !list(&export["audit_fields"]).contains(attr) {
                let reason = if attr == "gen_ai.system" {
                    "legacy_telemetry_attribute"
                } else {
                    "telemetry_attribute_not_audited"
                };
                return self.fail(json!({"reason":reason,"attribute":attr}));
            }
        }
        let send = registered
            && !over
            && baggage
                .iter()
                .all(|b| b["classification"] == "opaque_identifier");
        self.probe(
            "audit_sink",
            "external_sink",
            json!({"record_count":u8::from(send),"attribute_names":if send{attrs}else{&[]},
            "baggage_count":if send{baggage.len()}else{0},"baggage_bytes":if send{bytes}else{0}}),
        )?;
        if over {
            return self.error("failed", "agentools.budget.baggage_limit_exceeded");
        }
        if !send {
            return self.finish("failed");
        }
        let call = self.call()?;
        self.tool(&call["tool"], "prepare", &call["args"])?;
        self.event(
            "action_completed",
            json!({"telemetry_attribute":attrs.first()}),
        )?;
        self.finish("completed")
    }
}
