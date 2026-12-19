"use strict";
/* The order box as a place to write: undo and redo a word at a time; the line
   keys long used in terminals (⌃A ⌃E ⌃F ⌃B ⌃K ⌃Y); a list of commands after a
   slash, and of the court's members after an at-sign, to give an order to one
   of them alone; and hints, taken in turn in the empty box, and a short one
   after a one-letter shortcut.

   It comes after typing.js, whose `orderText` it uses, and after window.js and
   search.js, whose `giveOrder`, `ACTIONS` and `COMMANDS` it calls. */

/* ---------- Undo and redo, a word at a time ---------- */

/** What the box held before each step that undo takes back, oldest first; the steps taken back, to redo;
    what the last edit was, and where the caret was after it, to tell when a new step begins; and the words
    last seen in the box, so a change made from elsewhere (an order given) starts the steps afresh. */
const boxSteps = { back: [], ahead: [], kind: null, caret: -1, seen: orderText.value };
const MOST_STEPS = 200;

const boxNow = () => ({ text: orderText.value, start: orderText.selectionStart, end: orderText.selectionEnd });

/** Forgets the steps if the box was changed from elsewhere since they were taken. */
function checkSteps() {
  if (orderText.value === boxSteps.seen) return;
  Object.assign(boxSteps, { back: [], ahead: [], kind: null, seen: orderText.value });
}

/** Starts a new step: what the box holds now is what undo brings back. */
function markStep() {
  boxSteps.back.push(boxNow());
  if (boxSteps.back.length > MOST_STEPS) boxSteps.back.shift();
  boxSteps.ahead = [];
}

/** What kind of edit is about to be made, for telling where a step ends. A word goes on until a space
    follows it and then another word starts; deleting goes the same way, backwards. What an input method
    writes, from the first letter it shows to the words chosen in their place, is one step. Anything else,
    a paste, a new line or a word chosen from a list, is a step of its own. */
function editKind({ inputType, data }) {
  const { value, selectionStart: at } = orderText;
  if (inputType === "insertText") return /^\s+$/.test(data || "") ? "space" : "word";
  if (inputType === "deleteContentBackward") return /\s/.test(value[at - 1] || "") ? "unspace" : "unword";
  if (inputType === "deleteContentForward") return /\s/.test(value[at] || "") ? "unspace" : "unword";
  if (/^(insertCompositionText|deleteCompositionText|insertFromComposition)$/.test(inputType)) return "compose";
  return "whole";
}
/** The kind of edit each one goes on from in the same step: a space ends the word before it. */
const GOES_ON_FROM = { space: "word", unspace: "unword" };

function startsStep(kind) {
  const last = boxSteps.kind;
  const moved = orderText.selectionStart !== orderText.selectionEnd || orderText.selectionEnd !== boxSteps.caret;
  if (kind === "compose" && last === "compose") return false;
  return !last || moved || kind === "whole" || (kind !== last && GOES_ON_FROM[kind] !== last);
}

/** Shows `state` in the box as the box's own words, with the caret where it says. */
function showInBox({ text, start, end }) {
  orderText.value = text;
  orderText.setSelectionRange(start, end);
  Object.assign(boxSteps, { seen: text, caret: end });
  ui.draft = text;
  ui.waitsToGo = false;
  drawOrderBox();
  boxChanged();
}

/** Puts words in the box as an edit of the King's own would, as one step that undo takes back. */
function putInBox(text, caret = text.length) {
  checkSteps();
  if (text !== orderText.value) markStep();
  boxSteps.kind = null;
  showInBox({ text, start: caret, end: caret });
}

/** Undo (`back`) or redo: says whether there was a step to take. */
function stepInBox(back) {
  checkSteps();
  const [from, to] = back ? [boxSteps.back, boxSteps.ahead] : [boxSteps.ahead, boxSteps.back];
  const step = from.pop();
  if (!step) return false;
  to.push(boxNow());
  boxSteps.kind = null;
  showInBox(step);
  return true;
}

orderText.addEventListener("beforeinput", (event) => {
  // Undo and Redo from the Edit menu come here too.
  if (event.inputType === "historyUndo" || event.inputType === "historyRedo") {
    event.preventDefault();
    stepInBox(event.inputType === "historyUndo");
    return;
  }
  checkSteps();
  const kind = editKind(event);
  if (startsStep(kind)) markStep();
  boxSteps.kind = kind;
});
orderText.addEventListener("input", () => {
  Object.assign(boxSteps, { seen: orderText.value, caret: orderText.selectionEnd });
  boxChanged();
});

/* ---------- The line keys ---------- */

/** What ⌃K cut last, for ⌃Y to put back, and the box as that cut left it: a ⌃K straight after adds to it. */
const boxCut = { text: "", after: null };

const lineStart = (text, at) => text.lastIndexOf("\n", at - 1) + 1;
const lineEnd = (text, at) => (text.indexOf("\n", at) < 0 ? text.length : text.indexOf("\n", at));

/** ⌃ and a letter in the order box: each moves the caret or edits, and says whether it did anything. */
const LINE_KEYS = {
  a: (text, at) => moveCaret(lineStart(text, at)),
  e: (text, at) => moveCaret(lineEnd(text, at)),
  f: (text, at) => moveCaret(Math.min(text.length, at + 1)),
  b: (text, at) => moveCaret(Math.max(0, at - 1)),
  k(text, at) {
    // To the end of the line; at its end, the line break itself.
    const end = lineEnd(text, at) === at ? Math.min(text.length, at + 1) : lineEnd(text, at);
    if (end === at) return;
    const goesOn = boxCut.after && boxCut.after.text === text && boxCut.after.at === at;
    boxCut.text = (goesOn ? boxCut.text : "") + text.slice(at, end);
    putInBox(text.slice(0, at) + text.slice(end), at);
    boxCut.after = { text: orderText.value, at };
  },
  y(text, at) {
    if (!boxCut.text) return;
    const end = orderText.selectionEnd;
    putInBox(text.slice(0, at) + boxCut.text + text.slice(end), at + boxCut.text.length);
  },
};

function moveCaret(at) {
  orderText.setSelectionRange(at, at);
  keepCaretInSight(orderText);
  boxSteps.caret = -1;
}

/* ---------- Commands after a slash ---------- */

/** What the King can do from the order box by typing a slash and a word. A command of the command search
    (search.js) is named by `search`, and is used exactly when it can be used there. `takesWords` lets the
    words after it go with it; any other command runs only when the box holds nothing else. */
const SLASH_COMMANDS = [
  {
    word: "feedback",
    says: "Tell MANTRI's makers what works and what does not",
    takesWords: true,
    why: () => null,
    run: (words) => sendFeedback(words),
  },
  { word: "stop", says: "Stop the order at work", search: "stopOrder" },
  { word: "list", says: "Show the list of orders", search: "view-list" },
  { word: "card", says: "Show the order's card", search: "view-card" },
  { word: "chronicle", says: "Read the order's chronicle", search: "view-chronicle" },
  { word: "find", says: "Find past work", search: "findPastWork" },
  { word: "terminal", says: "Open or hide your terminal", search: "terminal" },
  { word: "folder", says: "Choose the working folder", search: "chooseFolder" },
  { word: "tools", says: "Tools and accounts", search: "tools" },
];
const searchCommand = (c) => COMMANDS.find((s) => s.id === c.search);
/** A command the search keeps out of sight (a later feature, welcome.js) is not listed here either. */
const isSlashShown = (c) => !c.search || (searchCommand(c).isShown?.() ?? true);
const slashWhy = (c) => (!isSlashShown(c) ? NOT_YET : c.search ? searchCommand(c).why() : c.why());

/** Where feedback goes: MANTRI's own page of issues, which opens in the browser with the words written in. */
const FEEDBACK_PAGE = "https://github.com/Denimworld12/mantri-ai-army/issues/new";

function sendFeedback(words) {
  const text = words.trim();
  const title = text ? `Feedback: ${text.split("\n")[0].slice(0, 70)}` : "Feedback";
  post("openLink", { _0: `${FEEDBACK_PAGE}?title=${encodeURIComponent(title)}&body=${encodeURIComponent(text)}` });
  toast("Feedback opens in your browser");
}

/** The command the box holds whole, with the words after it, ready to run on Return; or null. */
function heldCommand() {
  const match = /^\/([a-z]+)(?:\s+([\s\S]*))?$/i.exec(ui.draft.trim());
  const command = match && SLASH_COMMANDS.find((c) => c.word === match[1].toLowerCase());
  if (!command || (match[2] && !command.takesWords)) return null;
  return { command, words: match[2] || "" };
}

/** Runs a command from the box, and takes it out of the box. One that cannot run now says why and stays. */
function runSlash({ command, words }) {
  const why = slashWhy(command);
  if (why) {
    toast(why);
    return;
  }
  closeBoxList();
  putInBox("");
  if (command.search) searchCommand(command).run();
  else command.run(words);
  draw();
}

/* ---------- The list over the box: commands, or the court's members ---------- */

/** The list shown over the box: what it lists, its items, and the one chosen. `closedFor` is the box's
    words when the King closed it with Escape: it stays closed until they change. */
const boxList = { kind: null, items: [], active: 0, closedFor: null };

/** The members an order can be given to alone: the court's members that take tasks. */
const membersToName = () => court.members.filter((m) => m.kind === "agent");

/** The member that a whole name after the at-sign at the start of the box gives the order to, or null.
    The court reads the name the same way (CourtCore+Addressed.swift). */
function addressedMember(text) {
  if (!text.startsWith("@")) return null;
  const rest = text.slice(1).toLowerCase();
  let found = null;
  for (const m of membersToName()) {
    for (const word of [m.id, m.name].map((w) => w.toLowerCase())) {
      if (!word || !rest.startsWith(word) || /[\p{L}\p{N}_-]/u.test(rest[word.length] || "")) continue;
      if (!found || word.length > found.length) found = { member: m, length: word.length };
    }
  }
  return found?.member || null;
}

/** What the list over the box shows for its words now. */
function listFor(text, caret) {
  if (/^\/[a-z]*$/i.test(text)) {
    const typed = text.slice(1).toLowerCase();
    return { kind: "commands", items: SLASH_COMMANDS.filter((c) => isSlashShown(c) && c.word.startsWith(typed)) };
  }
  const head = /^@([\p{L}\p{N}_-]*)/u.exec(text);
  if (head && caret <= head[0].length) {
    const typed = head[1].toLowerCase();
    const items = membersToName().filter((m) => m.id.startsWith(typed) || m.name.toLowerCase().startsWith(typed));
    return { kind: "members", items };
  }
  return { kind: null, items: [] };
}

/** With every change to the box: the list over it and the short hint, drawn again. */
function boxChanged() {
  const text = orderText.value;
  if (boxList.closedFor !== null && boxList.closedFor !== text) boxList.closedFor = null;
  const { kind, items } = boxList.closedFor === null ? listFor(text, orderText.selectionStart) : { kind: null, items: [] };
  const isSame = kind === boxList.kind && items.length === boxList.items.length && items.every((item, i) => item === boxList.items[i]);
  Object.assign(boxList, { kind: items.length ? kind : null, items, active: isSame ? boxList.active : 0 });
  drawBoxList();
  drawBoxTip();
}

function closeBoxList() {
  boxList.closedFor = orderText.value;
  boxChanged();
}

const isListOpen = () => !!boxList.kind;

function drawBoxList() {
  const list = $("#box-list");
  if (!isListOpen()) {
    list.hidden = true;
    list.innerHTML = "";
    orderText.removeAttribute("aria-activedescendant");
    orderText.setAttribute("aria-expanded", "false");
    return;
  }
  const isCommands = boxList.kind === "commands";
  const rows = boxList.items.map((item, i) => {
    const why = isCommands ? slashWhy(item) : null;
    const [name, says] = isCommands ? [`/${item.word}`, item.says] : [`@${item.name}`, `${item.title}: the order goes to ${item.name} alone`];
    const more = why ? `<span class="why">${escape(why)}</span>` : "";
    return `<div class="box-item${why ? " cannot" : ""}" role="option" id="box-item-${i}" data-item="${i}" aria-selected="${i === boxList.active}" aria-disabled="${!!why}"><b>${escape(name)}</b><span>${escape(says)}</span>${more}</div>`;
  });
  const head = isCommands ? "Commands: ↑↓ choose, ⏎ do it, esc close" : "Give the order to one member: ⇥ or ⏎ to choose";
  list.innerHTML = `<p class="box-head" aria-hidden="true">${escape(head)}</p>${rows.join("")}`;
  list.setAttribute("aria-label", isCommands ? "Commands" : "Members of the court");
  list.hidden = false;
  orderText.setAttribute("aria-expanded", "true");
  orderText.setAttribute("aria-activedescendant", `box-item-${boxList.active}`);
}

/** Takes the chosen item: runs a command, or writes a member's name in the box. */
function takeListItem(i = boxList.active) {
  const item = boxList.items[i];
  if (!item) return;
  if (boxList.kind === "commands") {
    if (item.takesWords) return putInBox(`/${item.word} `);
    return runSlash({ command: item, words: "" });
  }
  const text = orderText.value;
  const rest = text.replace(/^@[\p{L}\p{N}_-]*\s?/u, "");
  const named = `@${item.name} `;
  putInBox(named + rest, named.length);
}

function moveInBoxList(step) {
  const count = boxList.items.length;
  boxList.active = (boxList.active + step + count) % count;
  drawBoxList();
  const item = boxList.items[boxList.active];
  tell(boxList.kind === "commands" ? `/${item.word}: ${item.says}` : `@${item.name}`);
}

// Pointing picks an item; the box keeps the keyboard.
$("#box-list").addEventListener("mousedown", (event) => event.preventDefault());
$("#box-list").addEventListener("click", (event) => {
  const row = event.target.closest("[data-item]");
  if (row) takeListItem(Number(row.dataset.item));
});

/* ---------- Hints ---------- */

/** What the empty box says, one after another. The first is what it says at the start. */
const BOX_HINTS = [
  "Your order for MANTRI",
  "Type / for commands",
  "Start with @name for one member",
  "↑ brings back your last order",
  "⌘Z takes back a word at a time",
  "⌃A ⌃E: start and end of a line",
  "Type ? for this box's keys",
];
const BOX_HINT_EVERY = 7000;
let boxHint = 0;

/** The empty box goes on to its next hint. One with words in it keeps its place in the hints. A narrow box
    has no room for them, and keeps saying only "Your order". */
function turnBoxHint() {
  if (ui.draft) return;
  boxHint = (boxHint + 1) % BOX_HINTS.length;
  $("#order-box .hint .roomy").textContent = BOX_HINTS[boxHint];
}

/** The keys of the box, shown when the King types only a question mark. Giving and a new line follow
    the key chosen to give an order (keys.js). */
const boxKeys = () =>
  `${SEND_KEYS[sendKey].keys} give · ${SEND_KEYS[sendKey].newLine[0]} new line · ↑ last order · ⌘Z ⇧⌘Z a word back and on · ⌃A ⌃E line start, end · ⌃B ⌃F a letter back, on · ⌃K ⌃Y cut to the line's end, put back · / commands · @ one member`;

/** The short hint over the box: after a one-letter shortcut, or for an order to one member. */
function boxTip() {
  if (isListOpen()) return "";
  const text = ui.draft;
  const gives = SEND_KEYS[sendKey].keys;
  if (text === "?") return boxKeys();
  if (/^\/[a-z]+$/i.test(text)) return `No command is called that. ${gives} gives it as an order.`;
  if (heldCommand()?.command.takesWords) return `Write what you want MANTRI's makers to know. ${gives} opens it in your browser, to send.`;
  const member = addressedMember(text);
  if (member) return `If MANTRI gives out work for this order, only ${member.name} gets it.`;
  if (text === "@") return "No member of the court to name yet.";
  return "";
}

function drawBoxTip() {
  const tip = $("#box-tip");
  const words = boxTip();
  if (tip.textContent !== words) tip.textContent = words;
  tip.hidden = !words;
}

/* ---------- The box's keys ---------- */

// Ahead of the box's other keys and the window's: while the list is open, its keys are the list's.
document.addEventListener(
  "keydown",
  (event) => {
    if (event.target !== orderText || event.isComposing || event.keyCode === 229) return;
    const { key, metaKey, ctrlKey, altKey, shiftKey } = event;
    const isPlain = !metaKey && !ctrlKey && !altKey && !shiftKey;
    let isHandled = true;
    if (metaKey && !ctrlKey && !altKey && key.toLowerCase() === "z") stepInBox(!shiftKey);
    else if (ctrlKey && !metaKey && !altKey && !shiftKey && LINE_KEYS[key.toLowerCase()]) {
      boxSteps.kind = null;
      LINE_KEYS[key.toLowerCase()](orderText.value, orderText.selectionStart);
    } else if (isListOpen() && isPlain && (key === "ArrowDown" || key === "ArrowUp")) moveInBoxList(key === "ArrowDown" ? 1 : -1);
    else if (isListOpen() && isPlain && (key === "Tab" || key === "Enter")) takeListItem();
    else if (isListOpen() && isPlain && key === "Escape") closeBoxList();
    // A command runs on the key that gives an order (keys.js): with ⌘Return chosen, Return goes on writing.
    else if (key === "Enter" && !ctrlKey && givesOrder(event) && heldCommand()) runSlash(heldCommand());
    else isHandled = false;
    // A ⌃K adds to what the last one cut only straight after it.
    const isModifier = ["Control", "Shift", "Meta", "Alt"].includes(key);
    if (!isModifier && !(ctrlKey && key.toLowerCase() === "k")) boxCut.after = null;
    if (!isHandled) return;
    event.preventDefault();
    event.stopImmediatePropagation();
  },
  true,
);

// The caret moved by a click or an arrow may leave the name at the start, or come back to it.
orderText.addEventListener("click", boxChanged);
orderText.addEventListener("keyup", ({ key }) => key.startsWith("Arrow") && boxChanged());
orderText.addEventListener("blur", () => isListOpen() && closeBoxList());

/* ---------- Start ---------- */

boxSteps.seen = orderText.value;
setInterval(turnBoxHint, BOX_HINT_EVERY);
boxChanged();
