//! Local CLI for a single conversation.
use agentools_bot::preset::*;
use agentools_runtime::{Result, orchestrator::inspect};
use agentools_store_sqlite::SqliteBotStore;
use std::{env, fs};

const USAGE: &str =
    "agentools-bot run|replay DB TRIGGER BODY [--spec FILE] [--http URL] | inspect DB TRIGGER";

fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    let reply = match args.as_slice() {
        [op, db, key] if op == "inspect" => {
            inspect(&SqliteBotStore::open(db)?, CONVERSATION, key)?.ok_or("no published reply")?
        }
        [op, db, key, body, options @ ..] if op == "run" || op == "replay" => {
            let mut spec = FRACTIONS.to_owned();
            let mut http = None;
            for pair in options.chunks(2) {
                match pair {
                    [flag, path] if flag == "--spec" => spec = fs::read_to_string(path)?,
                    [flag, url] if flag == "--http" => http = Some(url.as_str()),
                    _ => return Err("expected --spec FILE or --http URL".into()),
                }
            }
            if op == "replay" && inspect(&SqliteBotStore::open(db)?, CONVERSATION, key)?.is_none() {
                return Err("no published reply".into());
            }
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .map_err(|e| agentools_runtime::RuntimeError::Execution(e.to_string()))?
                .block_on(run(db, &spec, key, body, http))?
        }
        _ => return Err(USAGE.into()),
    };
    println!("{reply}");
    Ok(())
}
