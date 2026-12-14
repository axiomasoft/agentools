//! Fractions preset with a trusted host lookup.
use agentools_core::bot_spec::BotSpec;
use agentools_runtime::{
    Result,
    history_port::LocalHistory,
    http_sse_model::HttpSseModel,
    orchestrator::{BotCompiler, ReadTools},
    scripted_model::ScriptedModel,
};
use serde_json::{Value, json};
use std::collections::BTreeMap;

/// Portable declaration used when no file is specified.
pub const FRACTIONS: &str = include_str!("../examples/fractions.bot.json");
/// One fixed local conversation for the CLI.
pub const CONVERSATION: &str = "local";
fn lookup(_: &str) -> Value {
    json!({"ref":"A7:2","text":"Compare 1/2 and 1/3 using sixths."})
}

/// An explicit HTTP endpoint replaces only the model binding.
pub async fn run(
    path: &str,
    spec: &str,
    key: &str,
    body: &str,
    http: Option<&str>,
) -> Result<Value> {
    let mut spec: BotSpec = serde_json::from_str(spec)?;
    spec.validate()?;
    let mut tools = ReadTools::new();
    tools.insert("example.lookup".into(), lookup);
    if let Some(url) = http {
        if spec.model == "demo.fixed" {
            spec.model = "local.http".into()
        }
        let models = BTreeMap::from([(spec.model.clone(), HttpSseModel::new(url)?)]);
        let bot = BotCompiler::compile(spec, tools, models, Some(LocalHistory))?;
        bot.run(
            &mut agentools_store_sqlite::conn::open(path)?,
            CONVERSATION,
            key,
            body,
        )
        .await
    } else {
        let models = BTreeMap::from([("demo.fixed".into(), ScriptedModel)]);
        let bot = BotCompiler::compile(spec, tools, models, Some(LocalHistory))?;
        bot.run(
            &mut agentools_store_sqlite::conn::open(path)?,
            CONVERSATION,
            key,
            body,
        )
        .await
    }
}
