//! A smoke run: the frame proves itself end to end, with nobody at the window.
//!
//! Set `MANTRI_FRAME_SMOKE` to a folder (by the host's name for it). Once the
//! page has its first snapshot, the frame chooses that folder as the folder
//! dialog would, types an order into the page's own order box and presses
//! Give Order. When the order has ended and its report has arrived, it opens
//! the order's card and reads the page's text, closes the window (which ends the engine as closing it by
//! hand does), and exits 0 if the page showed the order and its report, or 1.
//! `MANTRI_FRAME_SMOKE_RESULT` names a file for the outcome as JSON; it is
//! printed to standard output too. A run that is not done within
//! `MANTRI_FRAME_SMOKE_SECONDS` (120) fails.

use std::time::{Duration, Instant};

use serde_json::{json, Value};

use crate::bridge::Action;

/// The order a smoke run gives.
pub const ORDER: &str = "Smoke test from the Windows frame: say hello.";

#[derive(Debug, PartialEq)]
pub enum Step {
    /// Choose this folder, as the folder dialog would.
    ChooseFolder(String),
    /// Run this script in the page.
    RunInPage(String),
}

pub struct Smoke {
    pub folder: String,
    pub limit: Duration,
    started: Instant,
    has_chosen: bool,
    is_ready: bool,
    has_folder: bool,
    has_given: bool,
    has_ended: bool,
    has_read: bool,
    report: Option<String>,
    notifications: Vec<Value>,
    pub log: Vec<String>,
    pub outcome: Option<(bool, Value)>,
}

impl Smoke {
    pub fn from_settings(setting: impl Fn(&str) -> Option<String>) -> Option<Smoke> {
        let folder = setting("MANTRI_FRAME_SMOKE").filter(|f| !f.trim().is_empty())?;
        let seconds = setting("MANTRI_FRAME_SMOKE_SECONDS").and_then(|s| s.parse().ok()).unwrap_or(120);
        Some(Smoke::new(folder, Duration::from_secs(seconds)))
    }

    pub fn new(folder: String, limit: Duration) -> Smoke {
        Smoke {
            folder,
            limit,
            started: Instant::now(),
            has_chosen: false,
            is_ready: false,
            has_folder: false,
            has_given: false,
            has_ended: false,
            has_read: false,
            report: None,
            notifications: vec![],
            log: vec![],
            outcome: None,
        }
    }

    fn note(&mut self, what: impl Into<String>) {
        let line = format!("{:>6.2}s {}", self.started.elapsed().as_secs_f32(), what.into());
        eprintln!("smoke: {line}");
        self.log.push(line);
    }

    /// What to do next, now that the frame has carried out `action`.
    pub fn saw(&mut self, action: &Action) -> Vec<Step> {
        let mut steps = vec![];
        match action {
            Action::Notify(notification) => {
                self.note(format!("notification: {} / {}", notification.title, notification.body));
                self.notifications.push(json!({"title": notification.title, "body": notification.body}));
            }
            Action::Alert(text) => self.finish(false, format!("alert: {text}")),
            Action::ToPage(line) => {
                let Ok(event) = serde_json::from_str::<Value>(line) else { return steps };
                let Some(name) = event.as_object().and_then(|o| o.keys().next()).cloned() else { return steps };
                if name == "snapshot" && !self.has_chosen {
                    self.has_chosen = true;
                    self.note("first snapshot shown; choosing the folder");
                    steps.push(Step::ChooseFolder(self.folder.clone()));
                }
                if name == "readinessChanged" && event.pointer("/readinessChanged/_0/ready").is_some() {
                    self.is_ready = true;
                }
                if name == "workspaceChanged" && event.pointer("/workspaceChanged/path").is_some_and(Value::is_string) {
                    self.note(format!("working folder: {}", event.pointer("/workspaceChanged/path").unwrap()));
                    self.has_folder = true;
                }
                if name == "folderRefused" {
                    self.finish(false, format!("folder refused: {line}"));
                }
                if name == "orderChanged" {
                    let status = event.pointer("/orderChanged/_0/status").and_then(Value::as_str).unwrap_or_default();
                    self.note(format!("order {status}"));
                    self.has_ended |= status != "running";
                }
                if name == "reportArrived" {
                    self.report = event.pointer("/reportArrived/_0/text").and_then(Value::as_str).map(str::to_string);
                    self.note(format!("report arrived: {:?}", self.report.as_deref().unwrap_or_default()));
                }
                if self.is_ready && self.has_folder && !self.has_given {
                    self.has_given = true;
                    self.note("typing the order into the page");
                    steps.push(Step::RunInPage(give_order_script()));
                }
                if self.has_ended && self.report.is_some() && !self.has_read {
                    self.has_read = true;
                    self.note("reading the page");
                    steps.push(Step::RunInPage(READ_PAGE.into()));
                }
            }
            _ => {}
        }
        steps
    }

    /// The page's text, as the smoke run's last step read it.
    pub fn read_page(&mut self, visible: &str, all: &str) {
        let report = self.report.clone().unwrap_or_default();
        let shows = |text: &str| text.contains(ORDER) || text.contains(&ORDER[..40]);
        let passed = !report.is_empty() && all.contains(&report) && shows(all);
        self.note(format!(
            "page read: report on the page: {}, visible: {}; order on the page: {}",
            all.contains(&report),
            visible.contains(&report),
            shows(all)
        ));
        let excerpt: String = visible.chars().take(1500).collect();
        self.outcome = Some((
            passed,
            json!({
                "passed": passed,
                "order": ORDER,
                "report": report,
                "reportVisible": visible.contains(&report),
                "notifications": self.notifications,
                "visibleTextExcerpt": excerpt,
            }),
        ));
    }

    /// Ends the run as failed, unless it has an outcome already.
    pub fn finish(&mut self, passed: bool, why: String) {
        if self.outcome.is_none() {
            self.note(why.clone());
            self.outcome = Some((passed, json!({"passed": passed, "why": why, "notifications": self.notifications})));
        }
    }

    pub fn is_late(&self) -> bool {
        self.started.elapsed() > self.limit
    }
}

/// Types the order into the page's order box and presses Give Order, once
/// the page lets it be given.
fn give_order_script() -> String {
    let order = serde_json::to_string(ORDER).unwrap();
    format!(
        r##"(function give(tries) {{
  const box = document.querySelector("#order-text"), button = document.querySelector("#give");
  if (box && button) {{
    box.value = {order};
    box.dispatchEvent(new Event("input", {{ bubbles: true }}));
    if (!button.disabled) return button.click();
  }}
  if (tries > 0) setTimeout(() => give(tries - 1), 250);
}})(80);"##
    )
}

/// Opens the order's card, as the King would to read the report, then reads
/// the page's text once it has drawn and hands it to the frame.
const READ_PAGE: &str = r##"setTimeout(() => {
  document.querySelector('[data-action="openCard"]')?.click();
  setTimeout(() => window.__TAURI_INTERNALS__.invoke("smoke_page", {
    visible: document.querySelector("#app").innerText,
    all: document.querySelector("#app").textContent,
  }), 1000);
}, 500);"##;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::notify::Notification;

    fn page(line: &str) -> Action {
        Action::ToPage(line.into())
    }

    #[test]
    fn a_smoke_run_chooses_the_folder_gives_the_order_and_reads_the_page() {
        let mut smoke = Smoke::new("/work".into(), Duration::from_secs(60));
        assert_eq!(smoke.saw(&page(r#"{"snapshot":{"_0":{}}}"#)), [Step::ChooseFolder("/work".into())]);
        assert!(smoke.saw(&page(r#"{"snapshot":{"_0":{}}}"#)).is_empty());
        assert!(smoke.saw(&page(r#"{"readinessChanged":{"_0":{"ready":{"version":"1","path":"/c"}}}}"#)).is_empty());
        let steps = smoke.saw(&page(r#"{"workspaceChanged":{"path":"/work"}}"#));
        assert!(
            matches!(&steps[..], [Step::RunInPage(script)] if script.contains("#order-text") && script.contains(ORDER))
        );
        assert!(smoke.saw(&page(r#"{"orderChanged":{"_0":{"status":"running"}}}"#)).is_empty());
        assert!(smoke.saw(&page(r#"{"orderChanged":{"_0":{"status":"reported"}}}"#)).is_empty());
        let steps = smoke.saw(&page(r#"{"reportArrived":{"_0":{"text":"Hello, my King."}}}"#));
        assert!(matches!(&steps[..], [Step::RunInPage(script)] if script.contains("smoke_page")));
        smoke.saw(&Action::Notify(Notification { title: "Report from MANTRI".into(), body: "Hello, my King.".into() }));

        smoke.read_page("Hello, my King.", &format!("{ORDER} Hello, my King."));
        let (passed, outcome) = smoke.outcome.clone().unwrap();
        assert!(passed, "{outcome}");
        assert_eq!(outcome["notifications"][0]["title"], "Report from MANTRI");
    }

    #[test]
    fn a_page_without_the_report_fails() {
        let mut smoke = Smoke::new("/work".into(), Duration::from_secs(60));
        smoke.saw(&page(r#"{"reportArrived":{"_0":{"text":"Hello."}}}"#));
        smoke.read_page("", ORDER);
        assert!(!smoke.outcome.unwrap().0);
    }

    #[test]
    fn an_alert_or_a_refused_folder_fails_the_run() {
        let mut smoke = Smoke::new("/work".into(), Duration::from_secs(60));
        smoke.saw(&Action::Alert("no engine".into()));
        assert!(!smoke.outcome.as_ref().unwrap().0);
        let mut smoke = Smoke::new("/work".into(), Duration::from_secs(60));
        smoke.saw(&page(r#"{"folderRefused":{"_0":"no"}}"#));
        assert!(!smoke.outcome.unwrap().0);
    }

    #[test]
    fn it_is_set_by_the_environment() {
        assert!(Smoke::from_settings(|_| None).is_none());
        let smoke = Smoke::from_settings(|name| (name == "MANTRI_FRAME_SMOKE").then(|| "/work".to_string())).unwrap();
        assert_eq!((smoke.folder.as_str(), smoke.limit), ("/work", Duration::from_secs(120)));
    }
}
