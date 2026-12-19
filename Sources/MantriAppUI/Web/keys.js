"use strict";
/* The window's keys: which key does each command, as it came and as the King
   has changed it; how a key that is pressed is named; and Settings > Keyboard,
   where a command's key is recorded, taken away or put back as it came, and a
   key that another command already has is named before it moves.

   A key is written as a menu on the Mac writes it: ⌃⌥⇧⌘ in that order, then
   the key itself ("⇧⌘K", "F6", "⌃`"). Only the changes are kept, by the app,
   with the rest of what the window keeps between launches (WindowMemory.swift);
   the app puts the menu bar's commands on the same keys (CourtCommands.swift).

   Loaded before settings.js, which lists the page, and before window.js, which
   runs each command when its key is pressed. */

/** Every command whose key can be changed, in the order the page lists them, with the key it came with
    ("" for none). `menu` marks one of the menu bar's (MenuCommand), whose key the app knows as well. */
const KEY_COMMANDS = [
  { id: "commandSearch", name: "Find a command", keys: "⌘K", group: "window", menu: true },
  { id: "findPastWork", name: "Find past work", keys: "⇧⌘F", group: "window", menu: true },
  { id: "newOrder", name: "New order", keys: "⌘N", group: "window", menu: true },
  { id: "orderBox", name: "Go to the order box", keys: "⌘L", group: "window", menu: true },
  { id: "stopOrder", name: "Stop order", keys: "⌘.", group: "window", menu: true },
  { id: "chooseFolder", name: "Choose folder", keys: "⌘O", group: "window", menu: true },
  { id: "keptFolders", name: "Kept folders", keys: "⇧⌘K", group: "window", menu: true },
  { id: "tools", name: "Tools and accounts", keys: "⌘,", group: "window", menu: true },
  { id: "terminal", name: "Your terminal", keys: "⌃`", group: "window", menu: true },
  { id: "tour", name: "Court tour", keys: "", group: "window", menu: true },
  { id: "whatChanged", name: "What changed", keys: "", group: "window", menu: true },
  { id: "toggleActivity", name: "Activity panel", keys: "⌥⌘1", group: "window" },
  { id: "toggleOrders", name: "Orders panel", keys: "⌥⌘2", group: "window" },
  { id: "toggleThread", name: "Fold or open the proceedings", keys: "⌥⌘3", group: "card" },
  { id: "hold", name: "Hold the court still", keys: "", group: "window" },
  { id: "zoomIn", name: "Draw the court larger", keys: "⌃⌘=", group: "window" },
  { id: "zoomOut", name: "Draw the court smaller", keys: "⌃⌘-", group: "window" },
  { id: "zoomReset", name: "The whole court in view again", keys: "⌃⌘0", group: "window" },
  { id: "nextRegion", name: "Next part of the window", keys: "F6", group: "window" },
  { id: "previousRegion", name: "Previous part of the window", keys: "⇧F6", group: "window" },
  { id: "copyReport", name: "Copy report", keys: "⇧⌘C", group: "card" },
  { id: "previousCard", name: "Previous card", keys: "⇧⌘[", group: "card" },
  { id: "nextCard", name: "Next card", keys: "⇧⌘]", group: "card" },
  { id: "putAside", name: "Set the card aside for later", keys: "⇧⌘M", group: "card" },
  { id: "nextQuestion", name: "Move the › on to the following question", keys: "⌘J", group: "card" },
];
const KEY_COMMAND = Object.fromEntries(KEY_COMMANDS.map((c) => [c.id, c]));

/* ---------- The key that gives an order ---------- */

/** The keys that give an order from the order box, by the King's choice, which the app keeps
    (`SendKey` in WindowMemory.swift). The other one makes a new line there. */
const SEND_KEYS = {
  return: { keys: "⏎", name: "Return", newLine: ["⌥⏎"] },
  command: { keys: "⌘⏎", name: "Command-Return", newLine: ["⏎", "⌥⏎"] },
};
let sendKey = SEND_KEYS[window.launchLooks?.sendKey] ? window.launchLooks.sendKey : "return";

/** Whether this Return, pressed in the order box, gives the order. Option-Return never does, and with
    Return chosen, neither does Shift-Return. */
const givesOrder = (event) => !event.altKey && (sendKey === "command" ? event.metaKey : !event.shiftKey);

function chooseSendKey(value) {
  if (!SEND_KEYS[value] || value === sendKey) return;
  sendKey = value;
  post("setSendKey", { _0: value });
  tell(`${SEND_KEYS[value].name} gives an order now.`);
}

function sendKeyPart() {
  const options = Object.entries(SEND_KEYS)
    .map(([value, { keys, name }]) => `<option value="${value}" ${value === sendKey ? "selected" : ""}>${escape(keys)} ${escape(name)}</option>`)
    .join("");
  const other = sendKey === "command" ? "Return makes a new line." : "Option-Return makes a new line.";
  return item(
    `<div class="item-row"><div class="words"><span id="send-key-name">Give an order with</span><span class="note">In the order box. ${other}</span></div><select data-send-key aria-labelledby="send-key-name">${options}</select></div>`,
    "sendKey",
  );
}

/** Keys the window keeps as they are, to show beside the ones that change: what each does, and its keys.
    The order box's follow the key chosen to give an order. */
const fixedKeys = () => [
  ["Close what is in front", ["Esc"]],
  ["Give the order", [SEND_KEYS[sendKey].keys]],
  ["A new line in the order box", SEND_KEYS[sendKey].newLine],
  ["Send what you wrote on a card", ["⏎"]],
  ["A new line in a card's box", ["⌥⏎"]],
  ["Your last order again, in the empty order box", ["↑"]],
  ["Undo and redo in the order box, a word at a time", ["⌘Z", "⇧⌘Z"]],
  ["The start and the end of a line in the order box", ["⌃A", "⌃E"]],
  ["A letter back and on in the order box", ["⌃B", "⌃F"]],
  ["Cut to the end of the line in the order box, and put it back", ["⌃K", "⌃Y"]],
  ["Commands, or an order to one member alone, at the start of the order box", ["/", "@"]],
  ["Choose an answer on a card", ["⌘1", "⌘2", "⌘3", "⌘4"]],
  ["Show the list, the card or the chronicle", ["⌃⌘1", "⌃⌘2", "⌃⌘3"]],
  ["Send the answer on a card", ["⌘⏎"]],
  ["Up and down a list of orders", ["↑", "↓"]],
  ["Along a row's own buttons, and back", ["→", "←"]],
  ["Scroll the card while you write", ["Page Up", "Page Down"]],
  ["Find in the open card; the next and previous match", ["⌘F", "⌘G", "⇧⌘G"]],
  ["Page size: larger, smaller, actual", ["⌘+", "⌘−", "⌘0"]],
  ["From one control to the next", ["⇥", "⇧⇥"]],
];

/** Keys a command cannot have, with what has them: macOS, or one of the keys above. */
const MAC_KEYS = {
  "⌘Q": "Quit",
  "⌘W": "Close Window",
  "⌘H": "Hide",
  "⌥⌘H": "Hide Others",
  "⌘M": "Minimize",
  "⌃⌘F": "Full Screen",
  "⌘C": "Copy",
  "⌘V": "Paste",
  "⌘X": "Cut",
  "⌘A": "Select All",
  "⌘Z": "Undo",
  "⇧⌘Z": "Redo",
  "⌘`": "moving to the app's next window",
  "⌘Space": "Spotlight",
  "⌃Space": "choosing the input source",
};
const WINDOW_KEYS = {
  "⌘1": "choosing an answer on a card",
  "⌘2": "choosing an answer on a card",
  "⌘3": "choosing an answer on a card",
  "⌘4": "choosing an answer on a card",
  "⌘↩": "sending the answer on a card",
  "⌘0": "the page size",
  "⌘=": "the page size",
  "⇧⌘=": "the page size",
  "⌘-": "the page size",
  "⌘F": "finding in the open card, or in Settings",
  "⌘G": "the next match in the open card",
  "⇧⌘G": "the previous match in the open card",
  "⌃⌘1": "showing the list",
  "⌃⌘2": "showing the card",
  "⌃⌘3": "reading the chronicle",
  "⌃A": "the start of a line in the order box",
  "⌃E": "the end of a line in the order box",
  "⌃B": "a letter back in the order box",
  "⌃F": "a letter on in the order box",
  "⌃K": "cutting to the end of a line in the order box",
  "⌃Y": "putting back what ⌃K cut in the order box",
};

/* ---------- Naming a key ---------- */

/** The key itself, from where it is on the keyboard: the same key whatever Shift or Option make it type. */
const CODE_KEYS = {
  Backquote: "`",
  Minus: "-",
  Equal: "=",
  BracketLeft: "[",
  BracketRight: "]",
  Backslash: "\\",
  Semicolon: ";",
  Quote: "'",
  Comma: ",",
  Period: ".",
  Slash: "/",
  Enter: "↩",
  NumpadEnter: "↩",
  Space: "Space",
  Backspace: "⌫",
  ArrowUp: "↑",
  ArrowDown: "↓",
  ArrowLeft: "←",
  ArrowRight: "→",
};
function keyOfCode(code, key, altKey) {
  if (!altKey && /^[a-z0-9]$/i.test(key)) return key.toUpperCase();
  if (/^Key[A-Z]$/.test(code)) return code.slice(3);
  if (/^Digit\d$/.test(code)) return code.slice(5);
  if (/^F([1-9]|1[0-9])$/.test(code)) return code;
  if (CODE_KEYS[code]) return CODE_KEYS[code];
  // A key made up without a place on the keyboard, as a script makes one.
  if (!code && /^F([1-9]|1[0-9])$/.test(key)) return key;
  if (!code && /^[a-z0-9]$/i.test(key)) return key.toUpperCase();
  return null;
}

/** The keys pressed, written as the menu bar writes them; null for a key no command can have, or a modifier alone. */
function pressedKeys(event) {
  const key = keyOfCode(event.code, event.key, event.altKey);
  if (!key) return null;
  return `${event.ctrlKey ? "⌃" : ""}${event.altKey ? "⌥" : ""}${event.shiftKey ? "⇧" : ""}${event.metaKey ? "⌘" : ""}${key}`;
}

const isFunctionKey = (keys) => /F\d+$/.test(keys);

/** Why a command cannot have these keys, or null when it can. */
function whyNotKeys(keys) {
  if (!keys) return "That key cannot be given to a command. Use a letter, a number or a sign with ⌘ or ⌃, or an F key.";
  if (!isFunctionKey(keys) && !/[⌘⌃]/.test(keys)) {
    return `${keys} would be typed into a box. Hold ⌘ or ⌃ with it, or use an F key.`;
  }
  if (MAC_KEYS[keys]) return `${keys} is ${MAC_KEYS[keys]}, which macOS keeps.`;
  if (WINDOW_KEYS[keys]) return `${keys} is kept for ${WINDOW_KEYS[keys]}.`;
  return null;
}

/* ---------- Which key does what ---------- */

/** What the King has changed: a command's id → its keys, "" for none. Only changes are kept. */
const keyChanges = {};
for (const [id, keys] of Object.entries(window.launchKeys || {})) {
  if (KEY_COMMAND[id] && typeof keys === "string" && (keys === "" || !whyNotKeys(keys))) keyChanges[id] = keys;
}

/** A kept key that no command can have, as from a file edited by hand, was let go: window.js tells the app
    as the page starts, so the menu bar never has it either. */
const keysLetGo = Object.keys(window.launchKeys || {}).length !== Object.keys(keyChanges).length;

/** The keys a command has now: "" when it has none. */
const keyOf = (id) => (Object.hasOwn(keyChanges, id) ? keyChanges[id] : (KEY_COMMAND[id]?.keys ?? ""));

/** The command, if any, whose keys these are now. */
const commandWithKeys = (keys, besides = null) => (keys ? KEY_COMMANDS.find((c) => c.id !== besides && keyOf(c.id) === keys) : undefined);

/** The command the keys of `event` are for now, or null. */
const boundCommand = (event) => commandWithKeys(pressedKeys(event))?.id ?? null;

/** A name with its keys after it, as a button's name or fact says it: "Find a command (⌘K)". */
const withKeys = (name, id) => (keyOf(id) ? `${name} (${keyOf(id)})` : name);
/** A command's keys as a key cap inside a button, or nothing when it has none. */
const keyCap = (id) => (keyOf(id) ? ` <kbd>${escape(keyOf(id))}</kbd>` : "");

/** Gives a command keys ("" for none), and has the app keep the change. */
function setKeys(id, keys) {
  if (KEY_COMMAND[id].keys === keys) delete keyChanges[id];
  else keyChanges[id] = keys;
  post("setKeys", { keys: { ...keyChanges } });
}

/* ---------- Settings > Keyboard ---------- */

/** The command whose new keys are being waited for; a refusal beside one; a key another command has. */
const keyboard = { recording: null, note: null, conflict: null };

function stopRecording() {
  keyboard.recording = null;
}

/** Takes the keys pressed while a command's keys were being recorded. */
function takeRecorded(id, keys) {
  const { name } = KEY_COMMAND[id];
  const why = whyNotKeys(keys);
  if (why) {
    keyboard.note = { id, text: why };
    tell(why);
    return;
  }
  keyboard.note = null;
  stopRecording();
  if (keyOf(id) === keys) return tell(`${name} keeps ${keys}.`);
  const other = commandWithKeys(keys, id);
  if (other) return askToMove(id, keys, other);
  setKeys(id, keys);
  tell(`${name}: ${keys}`);
}

/** Keys another command already has: it is named, and they move only when the King says so. */
function askToMove(id, keys, other) {
  keyboard.conflict = { id, keys, other: other.id };
  tell(`${keys} is already the key for ${other.name}.`);
  setTimeout(() => withKey(`moveKeys:${id}`)?.focus(), 0);
}

const KEY_ACTIONS = {
  recordKey(id) {
    Object.assign(keyboard, { note: null, conflict: null });
    if (keyboard.recording === id) return stopRecording();
    keyboard.recording = id;
    tell(`Press the new keys for ${KEY_COMMAND[id].name}. Escape leaves them as they are.`);
  },
  removeKeys(id) {
    Object.assign(keyboard, { recording: null, note: null, conflict: null });
    setKeys(id, "");
    tell(`${KEY_COMMAND[id].name} has no key now.`);
    // The button goes with the keys; the focus stays on the row, on the button to change them.
    setTimeout(() => withKey(`recordKey:${id}`)?.focus(), 0);
  },
  restoreKeys(id) {
    const { name, keys } = KEY_COMMAND[id];
    Object.assign(keyboard, { recording: null, note: null, conflict: null });
    const other = commandWithKeys(keys, id);
    if (other) return askToMove(id, keys, other);
    setKeys(id, keys);
    tell(keys ? `${name}: ${keys} again` : `${name} has no key again.`);
    setTimeout(() => withKey(`recordKey:${id}`)?.focus(), 0);
  },
  moveKeys(id) {
    const { keys, other } = keyboard.conflict;
    keyboard.conflict = null;
    setKeys(other, "");
    setKeys(id, keys);
    tell(`${KEY_COMMAND[id].name}: ${keys}. ${KEY_COMMAND[other].name} has no key now.`);
    setTimeout(() => withKey(`recordKey:${id}`)?.focus(), 0);
  },
  keepKeys(id) {
    keyboard.conflict = null;
    tell("Nothing was changed.");
    setTimeout(() => withKey(`recordKey:${id}`)?.focus(), 0);
  },
  askToResetKeys() {
    Object.assign(keyboard, { recording: null, note: null, conflict: null });
    ui.dialog = { kind: "resetKeys" };
  },
};

/** Every key back as it came: the dialog's Reset all. */
function resetKeys() {
  for (const id of Object.keys(keyChanges)) delete keyChanges[id];
  post("setKeys", { keys: {} });
  tell("Every key is back as it came.");
}

const keysChanged = () => Object.keys(keyChanges).length > 0;

function keyRow(c) {
  const keys = keyOf(c.id);
  const isRecording = keyboard.recording === c.id;
  const shown = isRecording
    ? '<span class="recording" aria-hidden="true">Press the new keys</span>'
    : keys
      ? `<kbd>${escape(keys)}</kbd>`
      : '<span class="note">No key</span>';
  const now = keys ? `, now ${keys}` : ", now no key";
  const change = button("recordKey", c.id, isRecording ? "Cancel" : "Change…", {
    look: `button small${isRecording ? " main" : ""}`,
    name: isRecording ? `Stop waiting for the new keys for ${c.name}` : `Change the key for ${c.name}${now}`,
    more: `aria-pressed="${isRecording}"`,
  });
  const remove = keys && !isRecording ? button("removeKeys", c.id, "Remove", { look: "button small ghost", name: `Remove the key for ${c.name}` }) : "";
  const restore =
    keys !== c.keys && !isRecording
      ? button("restoreKeys", c.id, c.keys ? `Restore ${escape(c.keys)}` : "Restore no key", {
          look: "button small ghost",
          name: c.keys ? `Restore ${c.keys} for ${c.name}` : `Restore no key for ${c.name}`,
        })
      : "";
  const { note, conflict } = keyboard;
  const other = conflict?.id === c.id && KEY_COMMAND[conflict.other];
  const asks = other
    ? `<div class="fact" role="alert">${ICONS.warning}<span>${escape(conflict.keys)} is already the key for ${escape(other.name)}. Use it here, and ${escape(other.name)} has no key.</span>${button("moveKeys", c.id, "Use it here", { look: "button small", name: `Use ${conflict.keys} for ${c.name}, and take it from ${other.name}` })}${button("keepKeys", c.id, "Keep as they were", { look: "button small ghost" })}</div>`
    : "";
  return item(
    `<div class="item-row key-row${isRecording ? " is-recording" : ""}"><div class="words"><span>${escape(c.name)}</span></div><span class="keys">${shown}</span><span class="key-tools">${restore}${remove}${change}</span></div>${note?.id === c.id ? saidBeside(note.text) : ""}${asks}`,
    `key-${c.id}`,
  );
}

function keyboardPage() {
  // A later feature's command is listed once the feature is out (welcome.js).
  const rows = (group) => KEY_COMMANDS.filter((c) => c.group === group && isCommandOut(c.id)).map(keyRow).join("");
  const reset = button("askToResetKeys", "", "Reset all…", { look: "button small", more: keysChanged() ? "" : "disabled" });
  // The chronicle's key is left out with it until it is out.
  const views = hasFeature("chronicle") ? null : ["Show the list or the card", ["⌃⌘1", "⌃⌘2"]];
  const fixed = fixedKeys().map((row) => (views && row[1].includes("⌃⌘3") ? views : row)).map(
    ([what, keys]) => `<div class="item-row key-row"><div class="words"><span>${escape(what)}</span></div><span class="keys">${keys.map((k) => `<kbd>${escape(k)}</kbd>`).join("")}</span></div>`,
  ).join("");
  return (
    group(
      "Keyboard",
      `<span class="spacer"></span><span data-setting="resetKeys">${reset}</span>`,
      `<p>Each command below runs on the keys shown, here, in the menu bar and in Find a command. Change one by pressing the new keys, take it away, or restore the one it came with. Keys another command already has are named first, and move only if you say so.</p>
      <h3 class="label">Anywhere in the window</h3>${rows("window")}<h3 class="label">On a card</h3>${rows("card")}`,
      "keys",
    ) +
    group("Giving an order", "", sendKeyPart()) +
    group("Keys that stay as they are", "", item(fixed), "fixedKeys")
  );
}

/* ---------- Recording ---------- */

// Ahead of every other key of the window: while keys are being recorded, the next ones pressed are the new keys.
document.addEventListener(
  "keydown",
  (event) => {
    const id = keyboard.recording;
    if (!id || event.isComposing || event.keyCode === 229) return;
    if (ui.page !== "keyboard" || ui.dialog) return stopRecording();
    const { key, metaKey, ctrlKey, altKey, shiftKey } = event;
    // A modifier on its own is the start of the keys, not the keys.
    if (["Shift", "Meta", "Control", "Alt", "CapsLock", "Fn"].includes(key)) return;
    // Tab goes on to the next control, as it always does, and the keys stay as they were.
    if (key === "Tab" && !metaKey && !ctrlKey && !altKey) {
      stopRecording();
      return drawSoon();
    }
    event.preventDefault();
    event.stopImmediatePropagation();
    if (key === "Escape" && !metaKey && !ctrlKey && !altKey && !shiftKey) {
      stopRecording();
      keyboard.note = null;
      tell(`${KEY_COMMAND[id].name} keeps its keys.`);
    } else takeRecorded(id, pressedKeys(event));
    draw();
  },
  true,
);

// A click anywhere but on the button that is waiting stops the waiting.
document.addEventListener("pointerdown", ({ target }) => {
  if (!keyboard.recording || target.closest?.(`[data-key="recordKey:${CSS.escape(keyboard.recording)}"]`)) return;
  stopRecording();
  drawSoon();
});
