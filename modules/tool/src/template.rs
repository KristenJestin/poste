//! Templates (`{name}`) and paths in JSON results (`items[].name`).
//!
//! A template always gives one string: it is put as one argument of a program, one header, one
//! URL, never split or given to a shell. `{{` and `}}` are literal braces.

use anyhow::{bail, Result};
use serde_json::Value;
use std::collections::BTreeMap;

/// Reads a secret from the keyring by its entry.
pub type Lookup<'a> = dyn Fn(&str) -> Result<String> + 'a;

/// Where the values of the templates come from.
pub struct Ctx<'a> {
    /// Vars, arguments and picked values (later ones shadow earlier ones).
    pub values: BTreeMap<String, Value>,
    /// Name of a secret -> keyring entry.
    pub secret_names: &'a BTreeMap<String, String>,
    /// Secrets read so far (their values are masked in every output).
    pub secrets: BTreeMap<String, String>,
    /// Reads a secret from the keyring (`None` in a dry run: the secret shows as •••).
    pub lookup: Option<&'a Lookup<'a>>,
}

pub const MASK: &str = "•••";

impl<'a> Ctx<'a> {
    pub fn new(secret_names: &'a BTreeMap<String, String>, lookup: Option<&'a Lookup<'a>>) -> Self {
        Self {
            values: BTreeMap::new(),
            secret_names,
            secrets: BTreeMap::new(),
            lookup,
        }
    }

    pub fn set(&mut self, name: &str, v: Value) {
        self.values.insert(name.to_string(), v);
    }

    pub fn set_str(&mut self, name: &str, v: &str) {
        self.set(name, Value::String(v.to_string()));
    }

    fn value(&mut self, name: &str) -> Result<String> {
        if let Some(v) = self.values.get(name) {
            return Ok(text(v));
        }
        if let Some(entry) = self.secret_names.get(name) {
            if let Some(v) = self.secrets.get(name) {
                return Ok(v.clone());
            }
            let Some(lookup) = self.lookup else {
                return Ok(MASK.to_string());
            };
            let v = lookup(entry)?;
            self.secrets.insert(name.to_string(), v.clone());
            return Ok(v);
        }
        bail!("unknown value {{{name}}}")
    }

    /// Expands a template.
    pub fn expand(&mut self, template: &str) -> Result<String> {
        let mut out = String::new();
        let mut rest = template;
        while let Some(i) = rest.find(['{', '}']) {
            out.push_str(&rest[..i]);
            let c = rest.as_bytes()[i];
            let after = &rest[i + 1..];
            if c == b'}' {
                if let Some(a) = after.strip_prefix('}') {
                    out.push('}');
                    rest = a;
                    continue;
                }
                bail!("lone }} in {template:?} (write }}}} for a brace)");
            }
            if let Some(a) = after.strip_prefix('{') {
                out.push('{');
                rest = a;
                continue;
            }
            let Some(end) = after.find('}') else {
                bail!("unclosed {{ in {template:?}");
            };
            let name = &after[..end];
            if !valid_ref(name) {
                bail!("invalid name {{{name}}} in {template:?}");
            }
            out.push_str(&self.value(name)?);
            rest = &after[end + 1..];
        }
        out.push_str(rest);
        Ok(out)
    }

    /// Hides the secrets read so far in a text that leaves the program.
    pub fn mask(&self, s: &str) -> String {
        mask_with(s, self.secrets.values())
    }
}

pub fn mask_with<'s>(s: &str, secrets: impl Iterator<Item = &'s String>) -> String {
    let mut out = s.to_string();
    let mut all: Vec<&String> = secrets.filter(|v| v.len() >= 4).collect();
    // Longest first, so a secret containing another is masked whole.
    all.sort_by_key(|v| std::cmp::Reverse(v.len()));
    for v in all {
        out = out.replace(v.as_str(), MASK);
    }
    out
}

/// A name in a template: a name, or `<source>.<field>` (a probe with several sources).
pub fn valid_ref(name: &str) -> bool {
    !name.is_empty() && name.split('.').all(valid_name)
}

pub fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

/// The names a template uses.
pub fn names(template: &str) -> Result<Vec<String>> {
    let empty = BTreeMap::new();
    let mut ctx = Ctx::new(&empty, None);
    let mut found = Vec::new();
    // Expand with a context that answers every name, recording them.
    let mut rest = template;
    while let Some(i) = rest.find('{') {
        let after = &rest[i + 1..];
        if let Some(a) = after.strip_prefix('{') {
            rest = a;
            continue;
        }
        let Some(end) = after.find('}') else {
            bail!("unclosed {{ in {template:?}");
        };
        let name = &after[..end];
        if !valid_ref(name) {
            bail!("invalid name {{{name}}} in {template:?}");
        }
        found.push(name.to_string());
        ctx.set_str(name, "");
        rest = &after[end + 1..];
    }
    ctx.expand(template)?;
    Ok(found)
}

/// A value as text: a string as is, a list as `a, b`, anything else as JSON.
pub fn text(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        Value::Array(a) => a.iter().map(text).collect::<Vec<_>>().join(", "),
        other => other.to_string(),
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Seg {
    Key(String),
    Index(usize),
    All,
}

fn segments(path: &str) -> Result<Vec<Seg>> {
    let mut out = Vec::new();
    if path.is_empty() || path == "." {
        return Ok(out);
    }
    for part in path.split('.') {
        let (key, mut rest) = match part.find('[') {
            Some(i) => (&part[..i], &part[i..]),
            None => (part, ""),
        };
        if !key.is_empty() {
            out.push(Seg::Key(key.to_string()));
        } else if rest.is_empty() {
            bail!("invalid path {path:?}");
        }
        while !rest.is_empty() {
            let Some(end) = rest.find(']') else {
                bail!("invalid path {path:?}");
            };
            let inner = &rest[1..end];
            if inner.is_empty() {
                out.push(Seg::All);
            } else {
                out.push(Seg::Index(inner.parse().map_err(|_| {
                    anyhow::anyhow!("invalid index [{inner}] in {path:?}")
                })?));
            }
            rest = &rest[end + 1..];
            if !rest.is_empty() && !rest.starts_with('[') {
                bail!("invalid path {path:?}");
            }
        }
    }
    Ok(out)
}

/// Checks a path's syntax: `a.b`, `a[0]`, `a[].b`, `.` (the whole result).
pub fn check_path(path: &str) -> Result<()> {
    segments(path).map(|_| ())
}

/// The value at `path` (`null` when absent); `[]` gives the list of what follows for each item.
pub fn pick(v: &Value, path: &str) -> Result<Value> {
    let segs = segments(path)?;
    Ok(walk(v, &segs))
}

fn walk(v: &Value, segs: &[Seg]) -> Value {
    let Some((first, rest)) = segs.split_first() else {
        return v.clone();
    };
    match first {
        Seg::Key(k) => v.get(k).map(|x| walk(x, rest)).unwrap_or(Value::Null),
        Seg::Index(i) => v.get(*i).map(|x| walk(x, rest)).unwrap_or(Value::Null),
        Seg::All => match v {
            Value::Array(a) => Value::Array(a.iter().map(|x| walk(x, rest)).collect()),
            _ => Value::Null,
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn expands_values_and_braces() {
        let empty = BTreeMap::new();
        let mut c = Ctx::new(&empty, None);
        c.set_str("service", "api");
        c.set("n", json!(3));
        c.set("l", json!(["a", "b"]));
        assert_eq!(c.expand("x/{service}/{n}").unwrap(), "x/api/3");
        assert_eq!(c.expand("{l}").unwrap(), "a, b");
        assert_eq!(c.expand("{{literal}}").unwrap(), "{literal}");
        assert!(c.expand("{missing}").is_err());
        assert!(c.expand("{open").is_err());
        assert!(c.expand("a } b").is_err());
        assert!(c.expand("{a b}").is_err());
    }

    #[test]
    fn secrets_are_read_once_and_masked() {
        let mut names = BTreeMap::new();
        names.insert("token".to_string(), "demo/token".to_string());
        let calls = std::cell::Cell::new(0);
        let lookup = |entry: &str| -> Result<String> {
            calls.set(calls.get() + 1);
            assert_eq!(entry, "demo/token");
            Ok("s3cr3t-value".into())
        };
        let mut c = Ctx::new(&names, Some(&lookup));
        assert_eq!(c.expand("Bearer {token}").unwrap(), "Bearer s3cr3t-value");
        c.expand("{token}").unwrap();
        assert_eq!(calls.get(), 1);
        assert_eq!(c.mask("got s3cr3t-value back"), "got ••• back");
    }

    #[test]
    fn a_dry_run_never_reads_a_secret() {
        let mut names = BTreeMap::new();
        names.insert("token".to_string(), "demo/token".to_string());
        let mut c = Ctx::new(&names, None);
        assert_eq!(c.expand("Bearer {token}").unwrap(), "Bearer •••");
    }

    #[test]
    fn names_of_a_template() {
        assert_eq!(names("{a}/{b}/{{c}}").unwrap(), ["a", "b"]);
        assert!(names("{a").is_err());
    }

    #[test]
    fn paths() {
        let v = json!({"items": [{"name": "a", "n": 1}, {"name": "b"}], "next": null, "s": "ok"});
        assert_eq!(pick(&v, "s").unwrap(), json!("ok"));
        assert_eq!(pick(&v, "items[].name").unwrap(), json!(["a", "b"]));
        assert_eq!(pick(&v, "items[0].n").unwrap(), json!(1));
        assert_eq!(pick(&v, "items[5].n").unwrap(), Value::Null);
        assert_eq!(pick(&v, "missing.x").unwrap(), Value::Null);
        assert_eq!(pick(&v, ".").unwrap(), v);
        assert_eq!(pick(&json!([1, 2]), "[1]").unwrap(), json!(2));
        assert!(check_path("a[x]").is_err());
        assert!(check_path("a[0]b").is_err());
        assert!(check_path("a..b").is_err());
    }
}
