//! The page of the module in the island's settings (`island/island.json`, key `settings`; format
//! in the root README): the folders searched, written in `files.toml`.

use crate::config::Config;
use anyhow::{bail, Context, Result};
use poste_core::Env;
use serde_json::{json, Value};
use std::path::PathBuf;
use toml_edit::{Array, DocumentMut};

/// The file itself: linked, the one of the data repository, so that the link stays.
fn real_file(env: &Env) -> PathBuf {
    let f = Config::file(env);
    f.canonicalize().unwrap_or(f)
}

pub fn page(env: &Env) -> Result<Value> {
    let cfg = Config::load(env)?;
    Ok(json!({
        "saved": env.display(&real_file(env)),
        "rows": [{ "id": "roots", "type": "list", "title": "Folders searched with SUPER+D",
                   "value": cfg.roots, "placeholder": "~/Documents" }],
    }))
}

pub fn set(env: &Env, key: &str, value: &str) -> Result<()> {
    if key != "roots" {
        bail!("unknown setting {key}");
    }
    let known = Config::load(env)?.roots;
    let mut roots: Vec<String> = Vec::new();
    for r in serde_json::from_str::<Vec<String>>(value).context("roots: not a list of folders")? {
        let r = r.trim().to_string();
        let r = if r.len() > 1 {
            r.trim_end_matches('/').to_string()
        } else {
            r
        };
        let p = env.expand(&r);
        if !p.is_absolute() {
            bail!("Start with / or ~/");
        }
        // One already there may be missing for now (a drive not mounted): it blocks nothing.
        if !p.is_dir() && !known.iter().any(|k| env.expand(k) == p) {
            bail!("{r} is not a folder");
        }
        if !roots.contains(&r) {
            roots.push(r);
        }
    }
    if roots.is_empty() {
        bail!("Keep at least one folder");
    }
    let file = real_file(env);
    let text = match std::fs::read_to_string(&file) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(e).with_context(|| format!("reading {}", file.display())),
    };
    let mut doc: DocumentMut = text.parse().context("invalid files.toml")?;
    let list = toml_edit::value(roots.iter().map(String::as_str).collect::<Array>());
    match doc.get_mut("roots") {
        // The comment after the list stays.
        Some(old) => {
            let decor = old.as_value().map(|v| v.decor().clone());
            *old = list;
            if let (Some(d), Some(v)) = (decor, old.as_value_mut()) {
                *v.decor_mut() = d;
            }
        }
        None => doc["roots"] = list,
    }
    Config::parse(&doc.to_string())?;
    if let Some(dir) = file.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = file.with_extension("toml.tmp");
    std::fs::write(&tmp, doc.to_string())?;
    std::fs::rename(&tmp, &file)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn roots_written_through_the_link() {
        let d = tempfile::tempdir().unwrap();
        let env = Env::with_home(d.path());
        fs::create_dir_all(d.path().join("docs")).unwrap();
        assert_eq!(page(&env).unwrap()["rows"][0]["value"], json!(["~"]));
        let link = Config::file(&env);
        fs::create_dir_all(link.parent().unwrap()).unwrap();
        let real = d.path().join("data.toml");
        fs::write(&real, "# mine\nroots = [\"~\"] # here\nlimit = 9\n").unwrap();
        std::os::unix::fs::symlink(&real, &link).unwrap();
        set(&env, "roots", "[\"~/docs/\", \"~/docs\", \"/\"]").unwrap();
        assert!(link.is_symlink());
        let t = fs::read_to_string(&real).unwrap();
        assert_eq!(t, "# mine\nroots = [\"~/docs\", \"/\"] # here\nlimit = 9\n");
        for bad in ["[]", "[\"docs\"]", "[\"~/none\"]", "3"] {
            assert!(set(&env, "roots", bad).is_err(), "{bad}");
        }
        assert!(set(&env, "limit", "3").is_err());
        assert_eq!(fs::read_to_string(&real).unwrap(), t);
        // A folder already there and gone for now stays, and can be taken out.
        fs::remove_dir(d.path().join("docs")).unwrap();
        set(&env, "roots", "[\"~/docs\", \"/\", \"~\"]").unwrap();
        set(&env, "roots", "[\"/\"]").unwrap();
        assert!(set(&env, "roots", "[\"/\", \"~/docs\"]").is_err());
    }
}
