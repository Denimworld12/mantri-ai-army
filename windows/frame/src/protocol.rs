//! What crosses the frame: the engine's greeting, and the page's messages.
//!
//! Commands and events themselves pass through as the JSON they are. The page
//! writes the commands and reads the events; the frame looks into an event
//! only to post a notification (see `notify`).

use serde::Deserialize;
use serde_json::Value;

/// The court contract this frame and its page speak: `CourtContract.version`
/// in `Sources/CourtContract/Contract.swift`. A test keeps the two equal.
pub const CONTRACT_VERSION: u64 = 34;

/// The first line each side says (`CourtGreeting` in the contract).
#[derive(Debug, PartialEq, Eq)]
pub enum Greeting {
    Hello { contract_version: u64 },
    Refused { reason: String },
}

impl Greeting {
    pub fn parse(line: &str) -> Option<Greeting> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        enum Wire {
            Hello {
                #[serde(rename = "contractVersion")]
                contract_version: u64,
            },
            Refused {
                reason: String,
            },
        }
        Some(match serde_json::from_str::<Wire>(line).ok()? {
            Wire::Hello { contract_version } => Greeting::Hello { contract_version },
            Wire::Refused { reason } => Greeting::Refused { reason },
        })
    }

    /// The frame's own hello, as one line.
    pub fn ours() -> String {
        format!(r#"{{"hello":{{"contractVersion":{CONTRACT_VERSION}}}}}"#)
    }
}

/// Everything the page may ask of what holds it (`PageMessage` in
/// `Sources/MantriAppUI/WebCourt.swift`), in the JSON Swift makes of an enum.
#[derive(Debug, PartialEq)]
pub enum PageMessage {
    /// The page has loaded and can take events.
    Ready,
    /// A `CourtCommand` for the court, as JSON.
    Send(Value),
    /// The menu commands that can be used now.
    MenuChanged(Vec<String>),
    ChooseFolder,
    Copy(String),
    /// Show a folder, by the engine's name for it, in the system's file browser.
    Reveal(String),
    OpenLink(String),
    TitleBarPressed(u32),
    /// A message the Mac app answers (terminal, menu bar, welcome, settings,
    /// PDFs and the like) that the frame has no use for: read and dropped.
    Ignored,
}

/// The page's messages that only the Mac app acts on (`PageMessage` cases in
/// `WebCourt.swift` other than those above).
const MAC_ONLY: &[&str] = &[
    "hideCommands",
    "keepWelcome",
    "openTerminal",
    "terminalInput",
    "resizeTerminal",
    "closeTerminal",
    "reconnect",
    "reloadWindow",
    "keepDraft",
    "changePageSize",
    "setSounds",
    "setFigureLabel",
    "setSendKey",
    "setFonts",
    "setCardSize",
    "setKeepsCardsLarge",
    "chime",
    "setKeys",
    "keepSleeping",
    "cardWoke",
    "loadGeneral",
    "setOpensAtLogin",
    "setNotifies",
    "openSystemSettings",
    "openPDF",
    "drawPDFPage",
    "closePDF",
    "saveToDownloads",
    "copyPicture",
];

impl PageMessage {
    pub fn parse(json: &str) -> Result<PageMessage, String> {
        let value: Value = serde_json::from_str(json).map_err(|error| format!("{error}"))?;
        let Some((name, values)) = value.as_object().filter(|o| o.len() == 1).and_then(|o| o.iter().next()) else {
            return Err(format!("not one message: {json}"));
        };
        let text = |key: &str| values.get(key).and_then(Value::as_str).map(str::to_string);
        let message = match name.as_str() {
            "ready" => Some(PageMessage::Ready),
            "send" => values.get("_0").filter(|c| c.is_object()).cloned().map(PageMessage::Send),
            "menuChanged" => values.get("_0").and_then(Value::as_array).map(|names| {
                PageMessage::MenuChanged(names.iter().filter_map(Value::as_str).map(str::to_string).collect())
            }),
            "chooseFolder" => Some(PageMessage::ChooseFolder),
            "copy" => text("_0").map(PageMessage::Copy),
            "reveal" => text("path").map(PageMessage::Reveal),
            "openLink" => text("_0").map(PageMessage::OpenLink),
            "titleBarPressed" => values
                .get("clicks")
                .and_then(Value::as_u64)
                .map(|clicks| PageMessage::TitleBarPressed(clicks.min(u32::MAX as u64) as u32)),
            other if MAC_ONLY.contains(&other) => Some(PageMessage::Ignored),
            _ => None,
        };
        message.ok_or_else(|| format!("not a message the frame knows: {json}"))
    }
}

/// One `CourtEvent` as a line of JSON.
pub fn event(name: &str, values: Value) -> String {
    serde_json::json!({ name: values }).to_string()
}

/// A `notice` event: something the King should be told that belongs to no order.
pub fn notice(text: &str) -> String {
    event("notice", serde_json::json!({ "_0": text }))
}

/// Only web and mail links leave the window, as on the Mac.
pub fn is_openable_link(address: &str) -> bool {
    let Some((scheme, _)) = address.split_once(':') else { return false };
    ["http", "https", "mailto"].iter().any(|s| s.eq_ignore_ascii_case(scheme))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn the_contract_version_is_the_courts() {
        let contract =
            std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../Sources/CourtContract/Contract.swift"))
                .expect("the court contract is beside the frame");
        let line = contract
            .lines()
            .find(|line| line.trim_start().starts_with("public static let version ="))
            .expect("the contract has a version");
        let version: u64 = line.rsplit('=').next().unwrap().trim().parse().unwrap();
        assert_eq!(version, CONTRACT_VERSION, "update CONTRACT_VERSION, and the frame, with the contract");
    }

    #[test]
    fn greetings_read_and_write_as_the_court_speaks_them() {
        assert_eq!(
            Greeting::parse(r#"{"hello":{"contractVersion":34}}"#),
            Some(Greeting::Hello { contract_version: 34 })
        );
        assert_eq!(
            Greeting::parse(r#"{"refused":{"reason":"The records are in use."}}"#),
            Some(Greeting::Refused { reason: "The records are in use.".into() })
        );
        assert_eq!(Greeting::parse(r#"{"snapshot":{}}"#), None);
        assert_eq!(Greeting::parse("not json"), None);
        assert_eq!(Greeting::parse(&Greeting::ours()), Some(Greeting::Hello { contract_version: CONTRACT_VERSION }));
    }

    #[test]
    fn every_message_the_page_posts_is_understood() {
        let cases = [
            (r#"{"ready":{}}"#, PageMessage::Ready),
            (
                r#"{"send":{"_0":{"issueOrder":{"text":"Hi"}}}}"#,
                PageMessage::Send(json!({"issueOrder": {"text": "Hi"}})),
            ),
            (r#"{"send":{"_0":{"refresh":{}}}}"#, PageMessage::Send(json!({"refresh": {}}))),
            (
                r#"{"menuChanged":{"_0":["tools","newOrder"]}}"#,
                PageMessage::MenuChanged(vec!["tools".into(), "newOrder".into()]),
            ),
            (r#"{"chooseFolder":{}}"#, PageMessage::ChooseFolder),
            (r#"{"copy":{"_0":"text"}}"#, PageMessage::Copy("text".into())),
            (r#"{"reveal":{"path":"/home/me"}}"#, PageMessage::Reveal("/home/me".into())),
            (r#"{"openLink":{"_0":"https://example.com"}}"#, PageMessage::OpenLink("https://example.com".into())),
            (r#"{"titleBarPressed":{"clicks":2}}"#, PageMessage::TitleBarPressed(2)),
            (r#"{"openTerminal":{"id":"t","columns":80,"rows":24}}"#, PageMessage::Ignored),
            (r#"{"terminalInput":{"id":"t","data":"bHM="}}"#, PageMessage::Ignored),
            (r#"{"hideCommands":{"_0":["tools"]}}"#, PageMessage::Ignored),
            (r#"{"keepWelcome":{"_0":{}}}"#, PageMessage::Ignored),
            (r#"{"reconnect":{}}"#, PageMessage::Ignored),
            (r#"{"setSounds":{"isOn":true}}"#, PageMessage::Ignored),
            (r#"{"openPDF":{"id":"p","data":""}}"#, PageMessage::Ignored),
        ];
        for (json, message) in cases {
            assert_eq!(PageMessage::parse(json).unwrap(), message, "{json}");
        }
    }

    #[test]
    fn what_the_page_does_not_say_is_refused() {
        for json in [
            r#"{"format":{}}"#,
            r#"{"copy":{}}"#,
            r#"{"send":{"_0":"refresh"}}"#,
            r#"{"ready":{},"copy":{}}"#,
            "[]",
            "x",
        ] {
            assert!(PageMessage::parse(json).is_err(), "{json}");
        }
    }

    #[test]
    fn a_notice_is_a_court_event() {
        assert_eq!(notice("Hello \"King\""), r#"{"notice":{"_0":"Hello \"King\""}}"#);
    }

    #[test]
    fn only_web_and_mail_links_open() {
        assert!(is_openable_link("https://example.com/a"));
        assert!(is_openable_link("HTTP://example.com"));
        assert!(is_openable_link("mailto:king@example.com"));
        assert!(!is_openable_link("file:///C:/Windows"));
        assert!(!is_openable_link("javascript:alert(1)"));
        assert!(!is_openable_link("ms-settings:"));
        assert!(!is_openable_link("example.com"));
    }
}
