//! MANTRI for Windows: a window that shows the court and holds its engine.
//!
//! The window shows the shared web page (`Sources/MantriAppUI/Web`, the same
//! files the Mac app shows) unchanged. The page reaches the frame through
//! `mantriHost.postMessage`, which the frame puts in the page before its
//! scripts run, and the frame hands it each court event through its
//! `receive(json)` (see `transport.js`). Commands and events travel to and
//! from the engine, `mantri-court serve --stdio`, as JSON lines; what only
//! the computer in hand can do (the clipboard, links, Explorer, the folder
//! dialog, notifications) the frame does itself. No port is opened.
//!
//! Closing the window closes the engine's input, and the engine ends every
//! session it started and then itself.

pub mod bridge;
pub mod engine;
pub mod notify;
pub mod paths;
pub mod protocol;
pub mod smoke;

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use tauri::webview::Color;
use tauri::{AppHandle, Manager, RunEvent, State, Theme, WebviewUrl, WebviewWindow, WebviewWindowBuilder};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_dialog::{DialogExt, MessageDialogKind};
use tauri_plugin_notification::NotificationExt;
use tauri_plugin_opener::OpenerExt;

use bridge::{Action, Bridge};
use engine::{Engine, EngineSpec, FromEngine};
use paths::Route;
use smoke::{Smoke, Step};

const WINDOW: &str = "court";
const TITLE: &str = "MANTRI AI Army";

/// Put in the page before its scripts run: the way `transport.js` finds the frame.
const HOST_SCRIPT: &str = r#"Object.defineProperty(window, "mantriHost", {
  value: Object.freeze({
    postMessage(json) {
      window.__TAURI_INTERNALS__.invoke("page_message", { json }).catch((error) => console.error(error));
    },
  }),
});"#;

/// Everything that reaches the frame, handled one at a time and in order.
enum Input {
    Page(String),
    Engine(FromEngine),
    FolderChosen(Result<Option<String>, String>),
}

struct Frame {
    bridge: Mutex<Bridge>,
    engine: Mutex<Option<Engine>>,
    inputs: Sender<Input>,
    smoke: Option<Mutex<Smoke>>,
    /// A smoke run has its outcome and the frame is on its way out.
    smoke_is_done: AtomicBool,
}

#[tauri::command]
fn page_message(json: String, frame: State<'_, Arc<Frame>>) {
    let _ = frame.inputs.send(Input::Page(json));
}

#[tauri::command]
fn smoke_page(visible: String, all: String, app: AppHandle, frame: State<'_, Arc<Frame>>) -> Result<(), String> {
    let smoke = frame.smoke.as_ref().ok_or("not a smoke run")?;
    let passed = {
        let mut smoke = smoke.lock().unwrap();
        smoke.read_page(&visible, &all);
        smoke.outcome.as_ref().is_some_and(|(passed, _)| *passed)
    };
    end_smoke(&app, &frame, passed);
    Ok(())
}

/// Closes the frame once a smoke run has its outcome. `shut_down` says it.
fn end_smoke(app: &AppHandle, frame: &Frame, passed: bool) {
    if !frame.smoke_is_done.swap(true, Ordering::SeqCst) {
        app.exit(if passed { 0 } else { 1 });
    }
}

/// Opens the window and starts the engine.
pub fn run() {
    let spec = EngineSpec::from_settings(|name| std::env::var(name).ok());
    let route = spec.as_ref().map(|spec| spec.route.clone()).unwrap_or(Route::Local);
    let (inputs, received) = mpsc::channel();
    let frame = Arc::new(Frame {
        bridge: Mutex::new(Bridge::new(route)),
        engine: Mutex::new(None),
        inputs,
        smoke: Smoke::from_settings(|name| std::env::var(name).ok()).map(Mutex::new),
        smoke_is_done: AtomicBool::new(false),
    });

    let app = tauri::Builder::default()
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_opener::init())
        .manage(frame.clone())
        .invoke_handler(tauri::generate_handler![page_message, smoke_page])
        .setup(move |app| {
            open_window(app.handle())?;
            let handle = app.handle().clone();
            let frame = frame.clone();
            thread::Builder::new().name("frame".into()).spawn(move || work(handle, frame, spec, received))?;
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("the window could not be made");

    app.run(|app, event| {
        if let RunEvent::Exit = event {
            shut_down(app);
        }
    });
}

fn open_window(app: &AppHandle) -> tauri::Result<WebviewWindow> {
    WebviewWindowBuilder::new(app, WINDOW, WebviewUrl::App("index.html".into()))
        .title(TITLE)
        .inner_size(1180.0, 760.0)
        .min_inner_size(980.0, 620.0)
        .theme(Some(Theme::Dark))
        .background_color(Color(0, 0, 0, 255))
        .initialization_script(HOST_SCRIPT)
        // The page is shown once and never leaves: links open in the browser.
        .on_navigation(|url| url.scheme() == "tauri" || url.host_str() == Some("tauri.localhost"))
        .build()
}

/// The frame's own thread: starts the engine, then handles what the page and
/// the engine say, one at a time.
fn work(app: AppHandle, frame: Arc<Frame>, spec: Result<EngineSpec, String>, inputs: Receiver<Input>) {
    match start_engine(spec, &frame) {
        Ok(()) => {}
        Err(why) => {
            let actions = frame.bridge.lock().unwrap().engine_failed_to_start(why);
            perform(&app, &frame, actions);
        }
    }
    if frame.smoke.is_some() {
        watch_the_clock(app.clone(), frame.clone());
    }
    for input in inputs {
        let actions = {
            let mut bridge = frame.bridge.lock().unwrap();
            match input {
                Input::Page(json) => bridge.from_page(&json),
                Input::Engine(heard) => bridge.from_engine(heard),
                Input::FolderChosen(chosen) => bridge.folder_chosen(chosen),
            }
        };
        perform(&app, &frame, actions);
    }
}

fn start_engine(spec: Result<EngineSpec, String>, frame: &Arc<Frame>) -> Result<(), String> {
    let spec = spec?;
    if let Route::Wsl { distro } = &spec.route {
        engine::check_wsl(distro).map_err(|missing| missing.message())?;
    }
    let (heard, hearing) = mpsc::channel();
    let engine = Engine::start(&spec, heard).map_err(|error| {
        format!("MANTRI's engine could not be started ({} {}): {error}", spec.program, spec.args.join(" "))
    })?;
    eprintln!("Started the engine, process {}: {} {}", engine.pid(), spec.program, spec.args.join(" "));
    *frame.engine.lock().unwrap() = Some(engine);
    let inputs = frame.inputs.clone();
    thread::Builder::new()
        .name("engine-events".into())
        .spawn(move || {
            for heard in hearing {
                if inputs.send(Input::Engine(heard)).is_err() {
                    break;
                }
            }
        })
        .map_err(|error| error.to_string())?;
    Ok(())
}

fn perform(app: &AppHandle, frame: &Arc<Frame>, actions: Vec<Action>) {
    let Some(window) = app.get_webview_window(WINDOW) else { return };
    for action in actions {
        match &action {
            Action::ToEngine(line) => {
                if let Some(engine) = frame.engine.lock().unwrap().as_ref() {
                    engine.send(line);
                }
            }
            Action::ToPage(line) => {
                let json = serde_json::to_string(line).expect("a string");
                let _ = window.eval(format!("window.receive && receive({json})"));
            }
            Action::Copy(text) => {
                if let Err(error) = app.clipboard().write_text(text.clone()) {
                    tell_page(&window, &format!("The text could not be copied: {error}"));
                }
            }
            Action::OpenLink(address) => {
                if let Err(error) = app.opener().open_url(address.clone(), None::<&str>) {
                    tell_page(&window, &format!("The link could not be opened: {error}"));
                }
            }
            Action::Reveal(path) => {
                if let Err(error) = app.opener().reveal_item_in_dir(path) {
                    tell_page(&window, &format!("{path} could not be shown: {error}"));
                }
            }
            Action::ChooseFolder(start) => {
                let mut dialog = app.dialog().file().set_parent(&window).set_title("Choose the working folder");
                if let Some(start) = start {
                    dialog = dialog.set_directory(start);
                }
                let inputs = frame.inputs.clone();
                dialog.pick_folder(move |chosen| {
                    let chosen = chosen.map(|folder| folder.into_path().map(|p| p.to_string_lossy().into_owned()));
                    let chosen = chosen.transpose().map_err(|error| error.to_string());
                    let _ = inputs.send(Input::FolderChosen(chosen));
                });
            }
            Action::StartDragging => {
                let _ = window.start_dragging();
            }
            Action::ToggleMaximized => {
                let _ = if window.is_maximized().unwrap_or(false) { window.unmaximize() } else { window.maximize() };
            }
            Action::Notify(notification) => {
                let shown = app.notification().builder().title(&notification.title).body(&notification.body).show();
                if let Err(error) = shown {
                    eprintln!("A notification could not be posted: {error}");
                }
            }
            Action::Alert(text) => {
                eprintln!("{text}");
                if frame.smoke.is_none() {
                    app.dialog().message(text).title(TITLE).kind(MessageDialogKind::Error).parent(&window).show(|_| {});
                }
            }
        }
        if let Some(smoke) = &frame.smoke {
            let (steps, outcome) = {
                let mut smoke = smoke.lock().unwrap();
                (smoke.saw(&action), smoke.outcome.as_ref().map(|(passed, _)| *passed))
            };
            for step in steps {
                match step {
                    Step::ChooseFolder(folder) => {
                        let _ = frame.inputs.send(Input::FolderChosen(Ok(Some(folder))));
                    }
                    Step::RunInPage(script) => {
                        let _ = window.eval(script);
                    }
                }
            }
            if let Some(passed) = outcome {
                end_smoke(app, frame, passed);
            }
        }
    }
}

/// Shows a notice on the page, for something that went wrong in the frame.
fn tell_page(window: &WebviewWindow, text: &str) {
    let json = serde_json::to_string(&protocol::notice(text)).expect("a string");
    let _ = window.eval(format!("window.receive && receive({json})"));
}

/// Fails a smoke run that has taken too long.
fn watch_the_clock(app: AppHandle, frame: Arc<Frame>) {
    thread::spawn(move || loop {
        thread::sleep(Duration::from_millis(500));
        let Some(smoke) = &frame.smoke else { return };
        let mut smoke = smoke.lock().unwrap();
        if smoke.outcome.is_some() {
            return;
        }
        if smoke.is_late() {
            let limit = smoke.limit;
            smoke.finish(false, format!("not done within {limit:?}"));
            drop(smoke);
            end_smoke(&app, &frame, false);
            return;
        }
    });
}

/// The window has closed: the engine is told to end, and given time to.
fn shut_down(app: &AppHandle) {
    let frame = app.state::<Arc<Frame>>();
    frame.bridge.lock().unwrap().closing();
    let engine = frame.engine.lock().unwrap().take();
    let status = engine.map(|engine| {
        let status = engine.shut_down(engine::SHUTDOWN_GRACE);
        eprintln!("The engine (process {}) has ended: {status:?}", engine.pid());
        status
    });
    if let Some(smoke) = &frame.smoke {
        let mut smoke = smoke.lock().unwrap();
        smoke.finish(false, "the window closed before the run was done".into());
        let (passed, mut outcome) = smoke.outcome.clone().expect("finished");
        outcome["engineExit"] = serde_json::json!(status.flatten().map(|s| s.to_string()));
        outcome["engineEndedCleanly"] = serde_json::json!(status.flatten().is_some_and(|s| s.success()));
        outcome["steps"] = serde_json::json!(smoke.log);
        // The run passes only if the engine also ended as it should once its input closed.
        let passed = passed && status.flatten().is_some_and(|s| s.success());
        outcome["passed"] = serde_json::json!(passed);
        let text = serde_json::to_string_pretty(&outcome).expect("json");
        println!("{text}");
        if let Ok(path) = std::env::var("MANTRI_FRAME_SMOKE_RESULT") {
            if let Err(error) = std::fs::write(&path, &text) {
                eprintln!("The smoke run's outcome could not be written to {path}: {error}");
            }
        }
        std::process::exit(if passed { 0 } else { 1 });
    }
}
