// SPDX-License-Identifier: MPL-2.0

//! JSON byte for byte as Go writes it: `alpha-admin` shares the files, and
//! programs compare and edit them as text.

use serde::{Serialize, de::DeserializeOwned};
use serde_json::Value;

use crate::error::Result;

/// One line, like `json.Marshal`.
pub fn compact<T: Serialize>(v: &T) -> Result<String> {
    Ok(escape(&serde_json::to_string(v)?, true))
}

/// Two spaces, like `json.MarshalIndent(v, "", "  ")`.
pub fn pretty<T: Serialize>(v: &T) -> Result<String> {
    Ok(escape(&serde_json::to_string_pretty(v)?, true))
}

/// What Go writes as `\u….` in strings. All of them are found only inside
/// strings, so the whole text may be replaced. The log keeps `<`, `>`, `&`.
pub fn escape(s: &str, html: bool) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '<' if html => out.push_str("\\u003c"),
            '>' if html => out.push_str("\\u003e"),
            '&' if html => out.push_str("\\u0026"),
            '\u{2028}' => out.push_str("\\u2028"),
            '\u{2029}' => out.push_str("\\u2029"),
            c => out.push(c),
        }
    }
    out
}

/// Like `json.Unmarshal`: a `null` field is a missing one, `null` alone is an
/// empty file, and bytes that are no text do not make the rest unreadable.
pub fn parse<T: DeserializeOwned + Default>(data: &[u8]) -> Result<T> {
    let mut v: Value = serde_json::from_str(&String::from_utf8_lossy(data))?;
    if v.is_null() {
        return Ok(T::default());
    }
    drop_nulls(&mut v);
    Ok(serde_json::from_value(v)?)
}

fn drop_nulls(v: &mut Value) {
    match v {
        Value::Object(m) => {
            m.retain(|_, v| !v.is_null());
            m.values_mut().for_each(drop_nulls);
        }
        Value::Array(a) => a.iter_mut().for_each(drop_nulls),
        _ => {}
    }
}

/// For `#[serde(skip_serializing_if)]`: Go's `omitempty`.
pub fn is_default<T: Default + PartialEq>(v: &T) -> bool {
    *v == T::default()
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use super::*;

    #[test]
    fn as_go_writes() {
        let m = BTreeMap::from([("b", "<a & b>\u{2028}\u{8}\u{1}\u{7f}é\n\"/"), ("a", "")]);
        assert_eq!(
            compact(&m).unwrap(),
            "{\"a\":\"\",\"b\":\"\\u003ca \\u0026 b\\u003e\\u2028\\b\\u0001\u{7f}é\\n\\\"/\"}"
        );
        assert_eq!(pretty(&Vec::<u8>::new()).unwrap(), "[]");
        let back: BTreeMap<String, String> = parse(b"{\"a\":null,\"b\":\"x\xff\"}").unwrap();
        assert_eq!(back, BTreeMap::from([("b".into(), "x\u{fffd}".into())]));
        assert_eq!(parse::<Vec<String>>(b" null\n").unwrap(), [""; 0]);
        assert!(parse::<Vec<String>>(b"").is_err());
    }
}
