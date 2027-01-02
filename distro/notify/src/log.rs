// SPDX-License-Identifier: MPL-2.0

//! The log: one JSON object per line on stderr with the fields and words the
//! Go programs use (`log/slog`), so that the same questions to the journal
//! find both.

use std::io::Write;

use serde_json::Value;

use crate::{json, time::Time};

pub type Field<'a> = (&'a str, Value);

pub fn info(msg: &str, fields: &[Field]) {
    write("INFO", msg, fields);
}

pub fn warn(msg: &str, fields: &[Field]) {
    write("WARN", msg, fields);
}

pub fn error(msg: &str, fields: &[Field]) {
    write("ERROR", msg, fields);
}

fn write(level: &str, msg: &str, fields: &[Field]) {
    // A log that cannot be written is no reason to stop.
    let _ = std::io::stderr().write_all(line(&Time::now(), level, msg, fields).as_bytes());
}

fn line(now: &Time, level: &str, msg: &str, fields: &[Field]) -> String {
    let mut out = format!(
        "{{\"time\":\"{now}\",\"level\":\"{level}\",\"msg\":{}",
        Value::from(msg)
    );
    for (k, v) in fields {
        out.push_str(&format!(",{}:{v}", Value::from(*k)));
    }
    json::escape(&out, false) + "}\n"
}

/// The text of an error as a field.
pub fn err(e: &impl ToString) -> Field<'static> {
    ("err", Value::from(e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn as_slog_writes() {
        let t = Time::ZERO;
        assert_eq!(
            line(
                &t,
                "INFO",
                "scrub",
                &[
                    ("pool", "a<b".into()),
                    ("errors", 0.into()),
                    ("err", Value::Null)
                ]
            ),
            "{\"time\":\"0001-01-01T00:00:00Z\",\"level\":\"INFO\",\"msg\":\"scrub\",\"pool\":\"a<b\",\"errors\":0,\"err\":null}\n"
        );
    }
}
