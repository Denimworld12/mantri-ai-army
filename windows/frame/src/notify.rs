//! DOOT's way out of the window: system notifications.
//!
//! An engine held over standard input and output has no system to post to,
//! so the frame posts them from the events it passes on, as the Mac app's
//! engine does (`Dispatch.swift`): one when MANTRI's report arrives, and one
//! when an order fails. An order the King stopped is no news to the King.

use std::collections::HashSet;

use serde_json::Value;

/// The longest body a notification is given, as on the Mac.
const BODY_LIMIT: usize = 180;

#[derive(Debug, PartialEq, Eq)]
pub struct Notification {
    pub title: String,
    pub body: String,
}

#[derive(Default)]
pub struct Notifier {
    /// The orchestrator's name, from the last snapshot.
    orchestrator: Option<String>,
    /// Orders already told of as failed, so that a repeated event is not news.
    failed: HashSet<String>,
}

impl Notifier {
    /// The notification an event calls for, if any.
    pub fn take(&mut self, event: &Value) -> Option<Notification> {
        if let Some(snapshot) = event.pointer("/snapshot/_0") {
            self.orchestrator = snapshot
                .get("court")
                .and_then(Value::as_array)
                .and_then(|court| court.iter().find(|p| p.get("kind").and_then(Value::as_str) == Some("orchestrator")))
                .and_then(|p| p.get("name").and_then(Value::as_str))
                .map(str::to_string);
            return None;
        }
        if let Some(report) = event.pointer("/reportArrived/_0") {
            let name = self.orchestrator.as_deref().unwrap_or("MANTRI");
            return Some(Notification {
                title: format!("Report from {name}"),
                body: body(report.get("text").and_then(Value::as_str).unwrap_or_default()),
            });
        }
        if let Some(order) = event.pointer("/orderChanged/_0") {
            let field = |key: &str| order.get(key).and_then(Value::as_str);
            let (Some(id), Some("failed"), Some(failure)) = (field("id"), field("status"), field("failure")) else {
                return None;
            };
            if !self.failed.insert(id.to_string()) {
                return None;
            }
            let text = shorten(field("text").unwrap_or_default(), 80);
            return Some(Notification {
                title: "An order failed".into(),
                body: format!("“{text}”: {}", body(failure)),
            });
        }
        None
    }
}

/// A text cut down to notification size: plain sentences, one paragraph.
pub fn body(text: &str) -> String {
    cut(&plain(text), BODY_LIMIT)
}

/// The first line of a text, cut to `limit` characters.
fn shorten(text: &str, limit: usize) -> String {
    cut(text.lines().next().unwrap_or_default().trim(), limit)
}

fn cut(text: &str, limit: usize) -> String {
    if text.chars().count() <= limit {
        return text.to_string();
    }
    let mut kept: String = text.chars().take(limit - 1).collect();
    kept.push('…');
    kept
}

/// Markdown read as plain text: marks and link targets left out, every line
/// run together into one paragraph.
fn plain(markdown: &str) -> String {
    let mut words = Vec::new();
    let mut in_code_block = false;
    for line in markdown.lines() {
        let line = line.trim();
        if line.starts_with("```") {
            in_code_block = !in_code_block;
            continue;
        }
        let line = if in_code_block {
            line
        } else {
            let line = line.trim_start_matches('#').trim_start_matches('>').trim_start();
            let line = ["- ", "* ", "+ "].iter().find_map(|b| line.strip_prefix(b)).unwrap_or(line);
            line.trim_start()
        };
        let line = without_link_targets(line);
        let line = if in_code_block { line } else { line.replace("**", "").replace("__", "").replace('`', "") };
        words.extend(line.split_whitespace().map(str::to_string));
    }
    words.join(" ")
}

/// `[words](address)` as `words`.
fn without_link_targets(line: &str) -> String {
    let mut out = String::new();
    let mut rest = line;
    while let Some(open) = rest.find('[') {
        let Some(close) = rest[open..].find("](").map(|i| open + i) else { break };
        let Some(end) = rest[close..].find(')').map(|i| close + i) else { break };
        out.push_str(&rest[..open]);
        out.push_str(&rest[open + 1..close]);
        rest = &rest[end + 1..];
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_report_is_posted_under_the_orchestrators_name() {
        let mut notifier = Notifier::default();
        let report =
            json!({"reportArrived": {"_0": {"id": "r", "orderID": "o", "text": "**Done.** See [the PR](https://x)."}}});
        assert_eq!(notifier.take(&report).unwrap().title, "Report from MANTRI");
        notifier.take(&json!({"snapshot": {"_0": {"court": [
            {"id": "acharya", "kind": "agent", "name": "ACHARYA"},
            {"id": "mantri", "kind": "orchestrator", "name": "MANTRI-JI"}
        ]}}}));
        assert_eq!(
            notifier.take(&report),
            Some(Notification { title: "Report from MANTRI-JI".into(), body: "Done. See the PR.".into() })
        );
    }

    #[test]
    fn a_failed_order_is_posted_once_and_a_stopped_one_never() {
        let mut notifier = Notifier::default();
        let failed = json!({"orderChanged": {"_0": {"id": "o1", "text": "Build it\nwith care", "status": "failed", "failure": "Claude is not signed in."}}});
        assert_eq!(
            notifier.take(&failed),
            Some(Notification {
                title: "An order failed".into(), body: "“Build it”: Claude is not signed in.".into()
            })
        );
        assert_eq!(notifier.take(&failed), None);
        let stopped = json!({"orderChanged": {"_0": {"id": "o2", "text": "x", "status": "stopped", "failure": "Stopped by the King."}}});
        assert_eq!(notifier.take(&stopped), None);
        let running = json!({"orderChanged": {"_0": {"id": "o3", "text": "x", "status": "running"}}});
        assert_eq!(notifier.take(&running), None);
        assert_eq!(notifier.take(&json!({"activity": {"_0": {}}})), None);
    }

    #[test]
    fn bodies_are_plain_and_short() {
        assert_eq!(body("# Title\n\n- one `two`\n- __three__"), "Title one two three");
        assert_eq!(body("```\nlet x = 1\n```"), "let x = 1");
        let long = "word ".repeat(100);
        let cut = body(&long);
        assert_eq!(cut.chars().count(), BODY_LIMIT);
        assert!(cut.ends_with('…'));
        assert_eq!(shorten(&"x".repeat(100), 80).chars().count(), 80);
    }
}
