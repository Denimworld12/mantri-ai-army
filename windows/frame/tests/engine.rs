//! The engine as the frame holds it: a real process over pipes, the
//! stand-in engine (`fake-engine.py`) behind it, and the bridge in between,
//! with no window.

use std::path::PathBuf;
use std::sync::mpsc::{self, Receiver};
use std::time::{Duration, Instant};

use mantri_frame::bridge::{Action, Bridge};
use mantri_frame::engine::{Engine, EngineSpec, FromEngine};
use mantri_frame::notify::Notification;
use mantri_frame::paths::Route;
use serde_json::Value;

const WAIT: Duration = Duration::from_secs(20);

fn fake_engine(env: &[(&str, &str)]) -> EngineSpec {
    let script = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests").join("fake-engine.py");
    EngineSpec {
        program: if cfg!(windows) { "python" } else { "python3" }.into(),
        args: vec![script.to_string_lossy().into_owned(), "serve".into(), "--stdio".into()],
        env: env.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect(),
        route: Route::Local,
    }
}

fn start(env: &[(&str, &str)]) -> (Engine, Receiver<FromEngine>) {
    let (heard, hearing) = mpsc::channel();
    let engine = Engine::start(&fake_engine(env), heard).expect("the stand-in engine starts");
    (engine, hearing)
}

/// Waits for the first thing heard that `matches` finds something in.
fn first<T>(hearing: &Receiver<FromEngine>, mut matches: impl FnMut(FromEngine) -> Option<T>) -> T {
    let deadline = Instant::now() + WAIT;
    while let Some(left) = deadline.checked_duration_since(Instant::now()) {
        let heard = hearing.recv_timeout(left).expect("the engine said nothing more in time");
        if let Some(found) = matches(heard) {
            return found;
        }
    }
    panic!("not heard in time");
}

fn event_named(name: &str) -> impl FnMut(FromEngine) -> Option<Value> + '_ {
    move |heard| match heard {
        FromEngine::Event(line) => serde_json::from_str::<Value>(&line).ok().filter(|e| e.get(name).is_some()),
        _ => None,
    }
}

#[test]
fn it_greets_and_then_answers_commands_line_by_line() {
    let (engine, hearing) = start(&[]);
    first(&hearing, |heard| matches!(heard, FromEngine::Ready).then_some(()));
    assert!(engine.send(r#"{"refresh":{}}"#));
    let snapshot = first(&hearing, event_named("snapshot"));
    assert_eq!(snapshot["snapshot"]["_0"]["contractVersion"], 34);

    let status = engine.shut_down(WAIT).expect("it ends");
    assert!(status.success(), "{status}");
    let ended = first(&hearing, |heard| match heard {
        FromEngine::Ended { errors, .. } => Some(errors),
        _ => None,
    });
    assert!(ended.contains("input closed"), "{ended}");
}

#[test]
fn an_engine_that_refuses_is_heard_with_its_reason() {
    let (engine, hearing) = start(&[("FAKE_ENGINE_REFUSE", "Another court holds the records.")]);
    let reason = first(&hearing, |heard| match heard {
        FromEngine::Refused(reason) => Some(reason),
        _ => None,
    });
    assert_eq!(reason, "Another court holds the records.");
    assert!(!engine.send(r#"{"refresh":{}}"#), "nothing more is sent to an engine that refused");
    assert_eq!(engine.shut_down(WAIT).and_then(|s| s.code()), Some(2));
}

#[test]
fn an_engine_that_speaks_another_contract_is_refused_by_the_frame() {
    let (engine, hearing) = start(&[("FAKE_ENGINE_CONTRACT", "5")]);
    let reason = first(&hearing, |heard| match heard {
        FromEngine::Refused(reason) => Some(reason),
        _ => None,
    });
    assert!(reason.contains("speaks contract 5, and this window speaks 34"), "{reason}");
    // Its input is closed, so it ends by itself.
    assert!(engine.shut_down(WAIT).is_some());
}

#[test]
fn an_engine_that_stops_by_itself_says_why() {
    let (engine, hearing) = start(&[("FAKE_ENGINE_CRASH", "1")]);
    first(&hearing, |heard| matches!(heard, FromEngine::Ready).then_some(()));
    engine.send(r#"{"refresh":{}}"#);
    let (status, errors) = first(&hearing, |heard| match heard {
        FromEngine::Ended { status, errors } => Some((status, errors)),
        _ => None,
    });
    assert_eq!(status.and_then(|s| s.code()), Some(3));
    assert!(errors.contains("crashed"), "{errors}");
}

#[test]
fn a_program_that_is_not_there_does_not_start() {
    let mut spec = fake_engine(&[]);
    spec.program = "mantri-court-that-is-not-installed".into();
    let (heard, _hearing) = mpsc::channel();
    assert!(Engine::start(&spec, heard).is_err());
}

/// The frame's whole round, without the window: the page says ready, a
/// folder is chosen, an order goes in, and its events come back for the page
/// with a notification for the report. Then the window closes.
#[test]
fn an_order_goes_in_and_its_events_come_back_for_the_page() {
    let log = std::env::temp_dir().join(format!("mantri-frame-test-{}.log", std::process::id()));
    let (engine, hearing) = start(&[("FAKE_ENGINE_LOG", &log.to_string_lossy())]);
    let mut bridge = Bridge::new(Route::Local);
    let mut for_page = vec![];
    let mut notifications = vec![];
    let mut perform = |actions: Vec<Action>, for_page: &mut Vec<String>| {
        for action in actions {
            match action {
                Action::ToEngine(line) => assert!(engine.send(&line)),
                Action::ToPage(line) => for_page.push(line),
                Action::Notify(notification) => notifications.push(notification),
                other => panic!("unexpected {other:?}"),
            }
        }
    };

    perform(bridge.from_page(r#"{"ready":{}}"#), &mut for_page);
    let folder = std::env::temp_dir().to_string_lossy().into_owned();
    perform(bridge.folder_chosen(Ok(Some(folder.clone()))), &mut for_page);
    perform(bridge.from_page(r#"{"send":{"_0":{"issueOrder":{"text":"Say hello"}}}}"#), &mut for_page);

    let deadline = Instant::now() + WAIT;
    while !for_page.iter().any(|line| line.starts_with(r#"{"reportArrived""#)) {
        let left = deadline.checked_duration_since(Instant::now()).expect("the report came in time");
        let heard = hearing.recv_timeout(left).expect("the engine went on");
        perform(bridge.from_engine(heard), &mut for_page);
    }

    let names: Vec<String> = for_page
        .iter()
        .map(|line| serde_json::from_str::<Value>(line).unwrap().as_object().unwrap().keys().next().unwrap().clone())
        .collect();
    let expected =
        ["snapshot", "readinessChanged", "backendsChanged", "readinessChanged", "workspaceChanged", "orderChanged"];
    assert_eq!(names[..expected.len()], expected);
    assert!(for_page
        .iter()
        .any(|line| line.contains(r#""status": "reported""#) || line.contains(r#""status":"reported""#)));
    assert_eq!(
        notifications,
        [Notification {
            title: "Report from MANTRI".into(),
            body: "My King, the stand-in engine heard: Say hello".into()
        }]
    );

    bridge.closing();
    assert!(engine.shut_down(WAIT).expect("it ends").success());
    let ended = first(&hearing, |heard| matches!(heard, FromEngine::Ended { .. }).then_some(heard));
    assert!(bridge.from_engine(ended).is_empty(), "the window's own closing is no news");

    let given = std::fs::read_to_string(&log).unwrap();
    let _ = std::fs::remove_file(&log);
    let given: Vec<&str> = given.lines().collect();
    assert_eq!(given[0], r#"{"hello":{"contractVersion":34}}"#);
    assert_eq!(given[1..3], [r#"{"refresh":{}}"#, r#"{"checkBackends":{}}"#]);
    assert_eq!(given[3], serde_json::json!({"chooseWorkspace": {"path": folder}}).to_string());
    assert_eq!(given[4], r#"{"issueOrder":{"text":"Say hello"}}"#);
}
