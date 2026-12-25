//! What the frame does with each thing the page or the engine says, as the
//! Mac app's `WebCourt` does: kept apart from the window so that it can be
//! tested without one. `lib.rs` carries out the actions.

use serde_json::Value;

use crate::engine::FromEngine;
use crate::notify::{Notification, Notifier};
use crate::paths::Route;
use crate::protocol::{self, PageMessage};

/// One thing for the frame to do.
#[derive(Debug, PartialEq)]
pub enum Action {
    /// A `CourtCommand` line for the engine.
    ToEngine(String),
    /// A `CourtEvent` line for the page's `receive`.
    ToPage(String),
    Copy(String),
    OpenLink(String),
    /// Show this folder, by Windows' name for it, in Explorer (Finder on a Mac).
    Reveal(String),
    /// Open the folder dialog, at this folder when one is given.
    ChooseFolder(Option<String>),
    StartDragging,
    ToggleMaximized,
    Notify(Notification),
    /// Something the King must be told in a dialog of its own, as the page
    /// may not be able to show it.
    Alert(String),
}

pub struct Bridge {
    route: Route,
    /// The page has said `ready` at least once.
    page_is_ready: bool,
    /// The engine has greeted the frame and takes commands.
    engine_is_ready: bool,
    /// The engine greeted the frame at some point.
    engine_has_greeted: bool,
    /// Commands given before the engine was ready, in order.
    waiting: Vec<String>,
    /// The engine has ended, or was never started.
    engine_has_ended: bool,
    /// The window is closing, so the engine's end is expected.
    is_closing: bool,
    /// The menu commands the page can take now. Kept for a menu to come.
    pub usable_commands: Vec<String>,
    notifier: Notifier,
}

impl Bridge {
    pub fn new(route: Route) -> Bridge {
        Bridge {
            route,
            page_is_ready: false,
            engine_is_ready: false,
            engine_has_greeted: false,
            waiting: vec![],
            engine_has_ended: false,
            is_closing: false,
            usable_commands: vec![],
            notifier: Notifier::default(),
        }
    }

    pub fn route(&self) -> &Route {
        &self.route
    }

    /// One message from the page, as the JSON it posted.
    pub fn from_page(&mut self, json: &str) -> Vec<Action> {
        let message = match PageMessage::parse(json) {
            Ok(message) => message,
            Err(error) => {
                eprintln!("The window asked for something the frame does not know: {error}");
                return vec![];
            }
        };
        match message {
            PageMessage::Ready => {
                // The first time, the page needs everything; after a reload,
                // a fresh snapshot.
                let first = !self.page_is_ready;
                self.page_is_ready = true;
                let mut actions = self.command(r#"{"refresh":{}}"#.into());
                if first {
                    actions.extend(self.command(r#"{"checkBackends":{}}"#.into()));
                }
                actions
            }
            PageMessage::Send(command) => self.command(command.to_string()),
            PageMessage::MenuChanged(commands) => {
                self.usable_commands = commands;
                vec![]
            }
            PageMessage::ChooseFolder => vec![Action::ChooseFolder(self.route.first_folder())],
            PageMessage::Copy(text) => vec![Action::Copy(text)],
            PageMessage::Reveal(path) => vec![Action::Reveal(self.route.to_host(&path))],
            PageMessage::OpenLink(address) if protocol::is_openable_link(&address) => vec![Action::OpenLink(address)],
            PageMessage::OpenLink(_) => vec![],
            PageMessage::TitleBarPressed(2) => vec![Action::ToggleMaximized],
            PageMessage::TitleBarPressed(_) => vec![Action::StartDragging],
            PageMessage::Ignored => vec![],
        }
    }

    /// The folder dialog's outcome: a folder by Windows' name, none if the
    /// King cancelled, or why the dialog failed. The court never hears of a
    /// failure of the dialog itself, so the page is told here.
    pub fn folder_chosen(&mut self, chosen: Result<Option<String>, String>) -> Vec<Action> {
        let result = match chosen {
            Ok(None) => return vec![],
            Ok(Some(folder)) => self.route.to_engine(&folder),
            Err(error) => Err(format!("The folder could not be chosen: {error}")),
        };
        match result {
            Ok(path) => self.command(serde_json::json!({"chooseWorkspace": {"path": path}}).to_string()),
            Err(why) => vec![Action::ToPage(protocol::event("folderRefused", serde_json::json!({"_0": why})))],
        }
    }

    /// Something the engine said.
    pub fn from_engine(&mut self, heard: FromEngine) -> Vec<Action> {
        match heard {
            FromEngine::Ready => {
                self.engine_is_ready = true;
                self.engine_has_greeted = true;
                std::mem::take(&mut self.waiting).into_iter().map(Action::ToEngine).collect()
            }
            FromEngine::Event(line) => {
                if !self.page_is_ready {
                    // The page asks for everything once it is ready.
                    return vec![];
                }
                let mut actions = vec![];
                if let Ok(event) = serde_json::from_str::<Value>(&line) {
                    actions.extend(self.notifier.take(&event).map(Action::Notify));
                }
                actions.insert(0, Action::ToPage(line));
                actions
            }
            FromEngine::Refused(reason) => {
                self.engine_has_ended = true;
                vec![Action::Alert(format!("MANTRI's engine would not open. {reason}"))]
            }
            FromEngine::Ended { status, errors } => {
                let was_running = !self.engine_has_ended;
                self.engine_is_ready = false;
                self.engine_has_ended = true;
                if self.is_closing || !was_running {
                    return vec![];
                }
                let how = status.map(|s| s.to_string()).unwrap_or_else(|| "ended".into());
                let said =
                    if errors.trim().is_empty() { String::new() } else { format!(" It said:\n\n{}", errors.trim()) };
                if !self.engine_has_greeted {
                    // Ended before it could say anything: MANTRI's Linux system
                    // would not start, or the engine is not where it belongs.
                    return vec![Action::Alert(format!(
                        "MANTRI's engine did not start ({how}). If MANTRI's setup has not finished, run it again.{said}"
                    ))];
                }
                let text =
                    format!("MANTRI's engine has stopped ({how}). Close the window and open MANTRI again.{said}");
                vec![Action::ToPage(protocol::notice(&text)), Action::Alert(text)]
            }
        }
    }

    /// The engine could not be started at all.
    pub fn engine_failed_to_start(&mut self, why: String) -> Vec<Action> {
        self.engine_has_ended = true;
        vec![Action::Alert(why)]
    }

    /// The window is closing: the engine's end is no news.
    pub fn closing(&mut self) {
        self.is_closing = true;
    }

    fn command(&mut self, line: String) -> Vec<Action> {
        if self.engine_has_ended {
            return vec![];
        }
        if self.engine_is_ready {
            vec![Action::ToEngine(line)]
        } else {
            self.waiting.push(line);
            vec![]
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wsl() -> Bridge {
        Bridge::new(Route::Wsl { distro: "MANTRI".into() })
    }

    fn ready(bridge: &mut Bridge) {
        bridge.from_engine(FromEngine::Ready);
        bridge.from_page(r#"{"ready":{}}"#);
    }

    #[test]
    fn the_first_ready_asks_for_everything_and_a_later_one_for_a_snapshot() {
        let mut bridge = wsl();
        bridge.from_engine(FromEngine::Ready);
        assert_eq!(
            bridge.from_page(r#"{"ready":{}}"#),
            [Action::ToEngine(r#"{"refresh":{}}"#.into()), Action::ToEngine(r#"{"checkBackends":{}}"#.into())]
        );
        assert_eq!(bridge.from_page(r#"{"ready":{}}"#), [Action::ToEngine(r#"{"refresh":{}}"#.into())]);
    }

    #[test]
    fn commands_given_before_the_engine_greets_wait_for_it_in_order() {
        let mut bridge = wsl();
        assert!(bridge.from_page(r#"{"ready":{}}"#).is_empty());
        assert!(bridge.from_page(r#"{"send":{"_0":{"issueOrder":{"text":"Go"}}}}"#).is_empty());
        assert_eq!(
            bridge.from_engine(FromEngine::Ready),
            [
                Action::ToEngine(r#"{"refresh":{}}"#.into()),
                Action::ToEngine(r#"{"checkBackends":{}}"#.into()),
                Action::ToEngine(r#"{"issueOrder":{"text":"Go"}}"#.into()),
            ]
        );
    }

    #[test]
    fn events_reach_the_page_once_it_is_ready_with_their_notifications() {
        let mut bridge = wsl();
        bridge.from_engine(FromEngine::Ready);
        let report = r#"{"reportArrived":{"_0":{"id":"r","orderID":"o","text":"Done."}}}"#;
        assert!(bridge.from_engine(FromEngine::Event(report.into())).is_empty());
        bridge.from_page(r#"{"ready":{}}"#);
        assert_eq!(
            bridge.from_engine(FromEngine::Event(report.into())),
            [
                Action::ToPage(report.into()),
                Action::Notify(Notification { title: "Report from MANTRI".into(), body: "Done.".into() })
            ]
        );
    }

    #[test]
    fn a_chosen_windows_folder_reaches_the_engine_by_its_linux_name() {
        let mut bridge = wsl();
        ready(&mut bridge);
        assert_eq!(
            bridge.from_page(r#"{"chooseFolder":{}}"#),
            [Action::ChooseFolder(Some(r"\\wsl.localhost\MANTRI\home".into()))]
        );
        assert_eq!(
            bridge.folder_chosen(Ok(Some(r"\\wsl.localhost\MANTRI\home\me\work".into()))),
            [Action::ToEngine(r#"{"chooseWorkspace":{"path":"/home/me/work"}}"#.into())]
        );
        assert!(bridge.folder_chosen(Ok(None)).is_empty());
    }

    #[test]
    fn a_windows_drive_folder_is_refused_on_the_page_and_never_reaches_the_engine() {
        let mut bridge = wsl();
        ready(&mut bridge);
        match &bridge.folder_chosen(Ok(Some(r"C:\Users\me\work".into())))[..] {
            [Action::ToPage(event)] => {
                assert!(event.starts_with(r#"{"folderRefused":{"_0":""#), "{event}");
                assert!(event.contains("can at most read Windows' drives"), "{event}");
            }
            other => panic!("not one refusal: {other:?}"),
        }
    }

    #[test]
    fn a_folder_the_engine_cannot_reach_is_refused_on_the_page() {
        let mut bridge = wsl();
        ready(&mut bridge);
        let refused = |actions: Vec<Action>| match &actions[..] {
            [Action::ToPage(event)] => event.clone(),
            other => panic!("not one event: {other:?}"),
        };
        let event = refused(bridge.folder_chosen(Ok(Some(r"\\server\share".into()))));
        assert!(event.starts_with(r#"{"folderRefused":{"_0":""#), "{event}");
        let event = refused(bridge.folder_chosen(Err("no dialog".into())));
        assert!(event.contains("The folder could not be chosen: no dialog"), "{event}");
    }

    #[test]
    fn host_actions_follow_the_page() {
        let mut bridge = wsl();
        ready(&mut bridge);
        assert_eq!(bridge.from_page(r#"{"copy":{"_0":"report"}}"#), [Action::Copy("report".into())]);
        assert_eq!(
            bridge.from_page(r#"{"reveal":{"path":"/home/me/kept"}}"#),
            [Action::Reveal(r"\\wsl.localhost\MANTRI\home\me\kept".into())]
        );
        assert_eq!(
            bridge.from_page(r#"{"openLink":{"_0":"https://example.com"}}"#),
            [Action::OpenLink("https://example.com".into())]
        );
        assert!(bridge.from_page(r#"{"openLink":{"_0":"file:///C:/"}}"#).is_empty());
        assert_eq!(bridge.from_page(r#"{"titleBarPressed":{"clicks":1}}"#), [Action::StartDragging]);
        assert_eq!(bridge.from_page(r#"{"titleBarPressed":{"clicks":2}}"#), [Action::ToggleMaximized]);
        assert!(bridge.from_page(r#"{"menuChanged":{"_0":["tools"]}}"#).is_empty());
        assert_eq!(bridge.usable_commands, ["tools"]);
        assert!(bridge.from_page("nonsense").is_empty());
    }

    #[test]
    fn an_engine_that_stops_by_itself_is_reported_and_one_told_to_is_not() {
        let mut bridge = wsl();
        ready(&mut bridge);
        let actions = bridge.from_engine(FromEngine::Ended { status: None, errors: "segfault".into() });
        assert!(
            matches!(&actions[..], [Action::ToPage(notice), Action::Alert(alert)] if notice.contains("segfault") && alert.contains("has stopped"))
        );
        assert!(
            bridge.from_page(r#"{"send":{"_0":{"refresh":{}}}}"#).is_empty(),
            "nothing goes to an engine that has ended"
        );

        let mut closing = wsl();
        ready(&mut closing);
        closing.closing();
        assert!(closing.from_engine(FromEngine::Ended { status: None, errors: String::new() }).is_empty());
    }

    #[test]
    fn an_engine_that_ends_before_it_greets_did_not_start() {
        let mut bridge = wsl();
        bridge.from_page(r#"{"ready":{}}"#);
        let actions = bridge.from_engine(FromEngine::Ended {
            status: None,
            errors: "execvpe(/opt/mantri/bin/mantri-court) failed: No such file or directory".into(),
        });
        assert!(
            matches!(&actions[..], [Action::Alert(alert)] if alert.starts_with("MANTRI's engine did not start") && alert.contains("execvpe")),
            "{actions:?}"
        );
    }

    #[test]
    fn a_refusal_is_said_once() {
        let mut bridge = wsl();
        assert_eq!(
            bridge.from_engine(FromEngine::Refused("The records are in use.".into())),
            [Action::Alert("MANTRI's engine would not open. The records are in use.".into())]
        );
        assert!(bridge.from_engine(FromEngine::Ended { status: None, errors: String::new() }).is_empty());
    }
}
