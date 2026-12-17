"use strict";
/* The window at work: what the King has open, what each button and key does,
   and the way to and from the app that holds this page.

   The page is a client of the court like any other. Events come in through
   `receive` and commands go out through `send`, both as the JSON that Swift's
   JSONEncoder makes of CourtEvent and CourtCommand. What only the app can do
   (the clipboard, Finder, the folder dialog, the menu bar) is asked for with a
   message of its own; WebCourt.swift lists them all. */

const ui = {
  card: null, // the order whose card is open
  cardOpener: null, // where the button it was opened from is, as placeOf gives it
  isCardFull: false,
  task: null, // the task to open in the card when it is next drawn
  page: null, // the settings page, one of PAGES
  pageOpener: null, // the same for the settings page
  findQuery: "", // what is typed in Find a setting
  sought: null, // the setting the King found, to bring into view at the next drawing
  general: null, // the Mac's own settings, as the app last said: see MacSettings.swift
  refusals: {}, // what the court said of a setting just changed, by the key of its control
  saving: null, // {key, until}: the setting whose answer from the court is awaited
  dialog: null, // {kind: "deleteOrder" or "removeKept", id}
  dialogOpener: null,
  member: null, // {id, isPinned}: whose details are out
  showsActivity: false,
  showsOrders: false,
  isHeld: false, // the King has asked the court to hold still
  draft: "",
  unread: [], // orders that ended while the King was busy with something else
  lastEnded: null,
  opened: {}, // tasks, lines and forms whose details are open, by id
};

/* ---------- To and from the app ---------- */

const post = (name, values = {}) => webkit.messageHandlers.court.postMessage(JSON.stringify({ [name]: values }));
const send = (command) => post("send", { _0: command });

/** Takes one CourtEvent as JSON. */
function receive(json) {
  take(JSON.parse(json));
  drawSoon();
}

let drawing = 0;
/** Draws once for any number of events taken together. A hidden window has no
    animation frames, but the menu bar still has to follow what it would show. */
function drawSoon() {
  if (drawing) return;
  drawing = document.hidden ? setTimeout(drawNow, 200) : requestAnimationFrame(drawNow);
}
function drawNow() {
  drawing = 0;
  draw();
}
/** What macOS has may have been changed in System Settings while the King was there. */
window.addEventListener("focus", () => ui.page === "general" && post("loadGeneral"));

document.addEventListener("visibilitychange", () => {
  if (!document.hidden || !drawing) return;
  cancelAnimationFrame(drawing);
  drawing = setTimeout(drawNow, 200);
});

/** The menu bar's commands that can be used now: each exactly when its button can. */
function usableCommands() {
  if (!court.isLoaded || ui.dialog) return [];
  if (!showsCourt()) return ["tools"];
  const commands = ["tools", "newOrder"];
  if (!runningRecords().length) commands.push("chooseFolder");
  if (court.keptWorktrees.length) commands.push("keptFolders");
  if (orderToStop()) commands.push("stopOrder");
  return commands;
}
/** The order Stop Order acts on: the one whose card is open, or the only one at work. Never a guess between two. */
function orderToStop() {
  if (ui.page) return null;
  const record = ui.card ? recordOf(ui.card) : runningRecords().length === 1 ? runningRecords()[0] : null;
  return record?.order.status === "running" ? record : null;
}

let told = null;
function tellMenu() {
  const commands = usableCommands();
  if (told === String(commands)) return;
  told = String(commands);
  post("menuChanged", { _0: commands });
}

/** Does what a command in the menu bar says. */
function runCommand(name) {
  if (!usableCommands().includes(name)) return;
  if (name === "tools") ACTIONS.openPage("tools");
  if (name === "keptFolders") ACTIONS.openPage("kept");
  if (name === "chooseFolder") ACTIONS.chooseFolder();
  if (name === "stopOrder") ACTIONS.stopOrder(orderToStop().order.id);
  if (name === "newOrder") Object.assign(ui, { page: null, card: null, cardOpener: null, member: null });
  draw();
  if (name === "newOrder") $("#order-text").focus();
}

/** Opens an order's card, as a click on its notification asks. A question being asked is left to be answered first. */
function showOrder(id) {
  if (!court.isLoaded) return false;
  if (!recordOf(id) || ui.dialog) return true;
  ACTIONS.openCard(id);
  draw();
  return true;
}

/** Takes the General settings as the app has them: see GeneralSettings in MacSettings.swift. */
function generalChanged(json) {
  const before = ui.general?.refusals || {};
  ui.general = JSON.parse(json);
  for (const [name, text] of Object.entries(ui.general.refusals)) if (before[name] !== text) tell(text);
  draw();
}

/* ---------- What events mean for the window ---------- */

/** How long the court may take to answer a change to a setting. An account is checked before it is answered. */
const ANSWER_WAIT = 8000;
const ACCOUNT_WAIT = 30000;

/** Waits for the court's answer to a change made on the settings page, to say it beside the setting. */
function awaitAnswer(key, wait = ANSWER_WAIT) {
  delete ui.refusals[key];
  ui.saving = { key, until: performance.now() + wait };
}
const isCheckingAnAccount = () => court.backends.some((b) => b.accounts.some((a) => caseOf(a.readiness) === "checking"));
/** A notice that answers a setting just changed is said beside it, since the settings cover the court's notices. */
function sayBesideSetting(text) {
  const { saving } = ui;
  if (!saving || !ui.page || performance.now() > saving.until) return false;
  ui.refusals[saving.key] = ui.refusals[saving.key] ? `${ui.refusals[saving.key]} ${text}` : text;
  if (!isCheckingAnAccount()) ui.saving = null;
  tell(text);
  return true;
}
/** The court has said what its settings are now; an account it is still checking may yet have something to say. */
function settingsAnswered() {
  if (ui.saving && !isCheckingAnAccount()) ui.saving = null;
}

/** Sparks to send at the next drawing, once the bodies they fly between are there. */
let flights = [];
const fly = (from, to, isWarm = false) => flights.push([from, to, isWarm]);

function orderGiven() {
  ui.card = null;
  ui.lastEnded = null;
  fly("box", "mid");
}

function taskChanged(task) {
  if (task.status === "running") fly("mid", task.id);
  else fly(task.id, "mid", true);
  // The first work an order hands out sends rings through the court.
  if (task.status === "running" && recordOf(task.orderID)?.delegations.length === 1) Scene.ripple();
  const words = { running: "is at work", completed: "handed the work back", failed: "did not finish", stopped: "was stopped" };
  tell(`${nameOf(task.persona)} ${words[task.status]}: ${task.summary}`);
}

function orderEnded(record) {
  const { id, status, text } = record.order;
  ui.lastEnded = id;
  Scene.pulse({ failed: "fail", stopped: "stop" }[status]);
  tell(`${{ reported: "MANTRI has reported on", failed: "The order failed", stopped: "The order was stopped" }[status]}: ${text}`);
  if (status === "failed") bringCard(id);
}

/** The card was brought by the court, not opened from a button. */
function reportCarried(record) {
  fly("mid", "doot", true);
  bringCard(record.order.id);
}

function stallFlagged() {
  fly("sarathi", "mid");
  tell(stallWords(court.stalls));
}

function orderForgotten(orderID) {
  if (ui.card === orderID) ui.card = null;
  if (ui.lastEnded === orderID) ui.lastEnded = null;
  ui.unread = ui.unread.filter((id) => id !== orderID);
}

/** Opens the card of an order that has ended, or says so quietly if the King is in the middle of something. */
function bringCard(orderID) {
  const bring = () => {
    if (!recordOf(orderID) || ui.card === orderID) return;
    const isBusy = ui.card || ui.draft || ui.page || ui.dialog || ui.member;
    if (isBusy) ui.unread = [...ui.unread.filter((id) => id !== orderID), orderID];
    else Object.assign(ui, { card: orderID, cardOpener: null });
    draw();
  };
  // The letter is seen to be carried first.
  if (Scene.isStill || document.hidden) bring();
  else setTimeout(bring, 1300);
}

/* ---------- Drawing ---------- */

/** Asks for the activity of the order on show when it is not held. */
function loadActivity() {
  const id = orderOnShow()?.order.id;
  if (!id || id === court.loadedOrderID || court.askedFor.has(id)) return;
  court.askedFor.add(id);
  send({ loadOrder: { orderID: id } });
}

let drawnBlocker = null;
function draw() {
  if (!court.isLoaded) return;
  loadActivity();
  drawnBlocker = orderBlocker();
  drawSetup();
  drawBar();
  drawNotices();
  drawPanels();
  drawTalk();
  drawCourt();
  drawDetails();
  drawCard();
  drawPage();
  drawDialog();
  for (const flight of flights) Scene.spark(...flight);
  flights = [];
  keepFocus();
  tellMenu();
}

setInterval(() => {
  if (document.hidden) return;
  tick();
  // A resting account frees up by the clock, with no event to say so.
  if (court.isLoaded && orderBlocker() !== drawnBlocker) draw();
}, 1000);

/** Says a change aloud to a screen reader. */
function tell(text) {
  const live = $("#live");
  live.textContent = "";
  setTimeout(() => (live.textContent = text), 60);
}

/** Says for a moment that something was done. */
function toast(text) {
  const el = $("#toast");
  el.textContent = text;
  el.classList.add("shown");
  tell(text);
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => el.classList.remove("shown"), 1600);
}

/* ---------- The keyboard focus ---------- */

let hadFocus = true; // something in the page had it, so something should have it again
let lastFocused = null; // what had it last
let usesKeys = false; // the last thing the King touched was the keyboard

/** A button that did its work and went away hands the focus on, never to nowhere,
    and the focus never stays on something that can no longer be seen or used.
    Focus that Tab took out of the page, past its last control, is left to come
    back in at the top. */
function keepFocus() {
  if (!hadFocus || ui.dialog) return;
  const isGone = (el) => !el?.isConnected || !el.checkVisibility() || !!el.closest("[inert]");
  const el = document.activeElement;
  if (el === document.body ? isGone(lastFocused) : isGone(el)) mainPlace()?.focus({ preventScroll: true });
}
/** Where the focus belongs when nothing else has it. */
function mainPlace() {
  if (ui.page) return $("#page nav [aria-current=true]");
  if (ui.card) return $("#card-scroll");
  if (!showsCourt()) return $("#setup .button.main:not([disabled])");
  return court.workspacePath ? $("#order-text") : $("#lines .button");
}
/** Where a button is: its key, and the part of the window it is in, since
    the same key can be in two (an order's line and its row in Orders). */
function placeOf(el) {
  return el?.dataset?.key ? { key: el.dataset.key, part: el.parentElement?.closest("[id]")?.id } : null;
}
/** Back to the button it was opened from, if that is still there. */
function returnTo(place) {
  const opener = place && withKey(place.key, document.getElementById(place.part) || document);
  (opener?.checkVisibility() ? opener : mainPlace())?.focus({ preventScroll: true });
}
const focusAfterPage = () => returnTo(ui.pageOpener);
const focusAfterCard = () => returnTo(ui.cardOpener);
const focusAfterDialog = () => returnTo(ui.dialogOpener);

document.addEventListener("focusin", ({ target }) => {
  hadFocus = true;
  lastFocused = target;
});

/* ---------- What the buttons do ---------- */

/** Every `data-action` in the window. The window is drawn again after each. */
const ACTIONS = {
  toggleActivity() {
    ui.showsActivity = !ui.showsActivity;
    if (isNarrow() && ui.showsActivity) ui.showsOrders = false;
  },
  toggleOrders() {
    ui.showsOrders = !ui.showsOrders;
    if (isNarrow() && ui.showsOrders) ui.showsActivity = false;
  },
  hold() {
    ui.isHeld = !ui.isHeld;
    setStillness();
  },
  openPage(page) {
    if (!ui.page) Object.assign(ui, { pageOpener: placeOf(document.activeElement), findQuery: "", refusals: {}, saving: null });
    ui.page = page;
    ui.member = null;
    if (page === "general") post("loadGeneral");
  },
  closePage() {
    ui.page = null;
  },
  goToSetting(value) {
    const [page, id] = value.split("/");
    ACTIONS.openPage(page);
    ui.findQuery = "";
    ui.sought = id;
  },
  toggleGeneral(name) {
    const g = ui.general;
    if (!g) return;
    delete g.refusals[name];
    if (name === "notifies") {
      g.notifies = !g.notifies;
      post("setNotifies", { isOn: g.notifies });
    } else {
      const isOn = !["on", "waitingForApproval"].includes(g.opensAtLogin);
      // Shown at once; the app says what macOS made of it.
      g.opensAtLogin = isOn ? "on" : "off";
      post("setOpensAtLogin", { isOn });
    }
  },
  openSystemSettings(pane) {
    post("openSystemSettings", { pane });
  },
  chooseFolder() {
    if (runningRecords().length) toast("The working folder cannot change while an order is running.");
    else post("chooseFolder");
  },
  showDetails(id) {
    if (ui.member?.id === id && ui.member.isPinned) ui.member = null;
    else {
      ui.member = { id, isPinned: true };
      if (usesKeys) setTimeout(() => $("#details button")?.focus(), 0);
    }
  },
  openWork(value) {
    const [orderID, taskID] = value.split("|");
    // Its button goes with the details, so the focus comes back to the member.
    const member = ui.member && { key: `showDetails:${ui.member.id}`, part: "bodies" };
    ACTIONS.openCard(orderID);
    ui.cardOpener = member;
    ui.task = taskID || null;
  },
  openCard(orderID) {
    if (ui.card !== orderID) ui.cardOpener = placeOf(pressed);
    Object.assign(ui, { card: orderID, task: null, page: null, member: null });
    ui.unread = ui.unread.filter((id) => id !== orderID);
  },
  closeCard() {
    // An ended order's tasks leave the court once its card has been read.
    if (ui.card === ui.lastEnded) ui.lastEnded = null;
    ui.card = null;
    ui.isCardFull = false;
  },
  resizeCard() {
    ui.isCardFull = !ui.isCardFull;
  },
  setAside(orderID) {
    ui.unread = ui.unread.filter((id) => id !== orderID);
  },
  stopTask(delegationID) {
    // From the details, the focus goes back to the member, and the details stay away.
    const member = $("#details").contains(document.activeElement) && ui.member.id;
    ui.member = null;
    send({ stopTask: { delegationID } });
    if (member) refocus(withKey(`showDetails:${member}`));
  },
  stopOrder(orderID) {
    send({ stopOrder: { orderID } });
  },
  toggleLine(id) {
    ui.opened[id] = !ui.opened[id];
    const line = orderOnShow()?.activity.find((a) => a.id === id);
    const key = `toggleLine:${id}`;
    const el = withKey(key)?.closest(".line");
    if (!line || !el) return;
    el.outerHTML = activityLine(line);
    withKey(key).focus({ preventScroll: true });
  },
  copyReport(orderID) {
    copy(recordOf(orderID).report.text);
  },
  copyResult(delegationID) {
    copy(court.records.flatMap((r) => r.delegations).find((t) => t.id === delegationID).result);
  },
  copyCommand: copy,
  reveal(path) {
    post("reveal", { path });
  },
  askToDelete(orderID) {
    ui.dialog = { kind: "deleteOrder", id: orderID };
  },
  askToRemove(delegationID) {
    ui.dialog = { kind: "removeKept", id: delegationID };
  },
  cancel() {
    ui.dialog = null;
  },
  confirm() {
    const { kind, id } = ui.dialog;
    ui.dialog = null;
    send(kind === "removeKept" ? { removeKeptWorktree: { delegationID: id } } : { deleteOrder: { orderID: id } });
  },
  dismiss(index) {
    court.notices.splice(Number(index), 1);
  },
  dismissAll() {
    court.notices = [];
  },
  checkAgain() {
    send({ checkBackendsAgain: {} });
  },
  useTool(backend) {
    send({ chooseBackend: { backend } });
  },
  removeAccount(accountID) {
    const tool = court.backends.find((b) => b.accounts.some((a) => a.id === accountID));
    if (tool) awaitAnswer(`accounts:${tool.id}`);
    send({ removeAccount: { accountID } });
  },
};

function copy(text) {
  post("copy", { _0: text });
  toast("Copied");
}

function giveOrder() {
  const text = ui.draft.trim();
  if (!text || orderBlocker()) return;
  ui.draft = "";
  send({ issueOrder: { text } });
  draw();
  $("#order-text").focus();
}

/** The button being pressed, while what it does is done. */
let pressed = null;
document.addEventListener("click", (event) => {
  const link = event.target.closest("a");
  if (link) {
    // The page itself never goes anywhere.
    event.preventDefault();
    post("openLink", { _0: link.href });
    return;
  }
  pressed = event.target.closest("[data-action]");
  if (!pressed) return;
  const isOpen = !!ui.dialog;
  ACTIONS[pressed.dataset.action](pressed.dataset.value);
  if (!isOpen && ui.dialog) ui.dialogOpener = placeOf(pressed);
  pressed = null;
  draw();
});

document.addEventListener("change", (event) => {
  // A menu's choice is sent at once; what is typed in a field is not, until its form is.
  if (event.target.matches("#page select[data-key]")) awaitAnswer(event.target.dataset.key);
  if (event.target.dataset.switching !== undefined) {
    send({ allowToolSwitching: { allowed: event.target.value === "on" } });
    return;
  }
  if (event.target.dataset.model !== undefined) {
    const command = { backend: event.target.dataset.model };
    if (event.target.value) command.model = event.target.value;
    send({ chooseModel: command });
    return;
  }
  const { persona } = event.target.dataset;
  if (persona === undefined) return;
  const command = {};
  if (persona) command.persona = persona;
  if (event.target.value) command.backend = event.target.value;
  send({ chooseBackend: command });
});

document.addEventListener("submit", (event) => {
  event.preventDefault();
  const form = event.target;
  const { backend } = form.dataset;
  const configPath = form.folder.value.trim();
  if (!configPath) return form.folder.focus();
  awaitAnswer(`accounts:${backend}`, ACCOUNT_WAIT);
  send({ addAccount: { backend, label: form.label.value.trim(), configPath } });
  form.reset();
  form.closest("details").open = false;
});

document.addEventListener(
  "toggle",
  ({ target }) => {
    if (target.dataset?.opens) ui.opened[target.dataset.opens] = target.open;
  },
  true,
);

/* ---------- Find a setting ---------- */

document.addEventListener("input", ({ target }) => {
  if (target.id !== "find-setting") return;
  ui.findQuery = target.value;
  draw();
  const query = ui.findQuery.trim();
  if (query) {
    const count = findSettings(query).length;
    tell(count ? plural(count, "setting") + " found" : "No setting found");
  }
});

/** The setting buttons the find field has found, or the page buttons, down the left. */
const listButtons = () => [...document.querySelectorAll("#page-list button")];

/** Arrow keys in the settings: up and down along the list on the left, and left
    and right from page to page anywhere but in a field that takes them itself. */
function arrowInPage(key) {
  const el = document.activeElement;
  const list = listButtons();
  const inList = list.includes(el);
  const isFind = el?.id === "find-setting";
  if ((key === "ArrowDown" || key === "ArrowUp") && (inList || isFind)) {
    if (ui.findQuery.trim()) {
      const next = isFind ? (key === "ArrowDown" ? 0 : -1) : list.indexOf(el) + (key === "ArrowDown" ? 1 : -1);
      if (next < 0 || next >= list.length) $("#find-setting").focus();
      else list[next].focus();
      return true;
    }
    if (isFind) return key === "ArrowDown" ? (list.find((b) => b.ariaCurrent === "true")?.focus(), true) : false;
    return turnPage(key === "ArrowDown" ? 1 : -1, true);
  }
  if (key === "ArrowLeft" || key === "ArrowRight") {
    if (el?.matches("input, textarea, select") || ui.findQuery.trim()) return false;
    return turnPage(key === "ArrowRight" ? 1 : -1, inList);
  }
  return false;
}
function turnPage(step, keepsFocusInList) {
  const next = PAGE_ORDER[PAGE_ORDER.indexOf(ui.page) + step];
  if (!next) return true;
  ACTIONS.openPage(next);
  draw();
  if (keepsFocusInList) $("#page-list [aria-current=true]").focus();
  return true;
}

/* ---------- The order box ---------- */

$("#order-text").addEventListener("input", (event) => {
  ui.draft = event.target.value;
  drawOrderBox();
});
$("#order-text").addEventListener("keydown", (event) => {
  // A Return that picks a word in an input method is not a Return.
  if (event.key !== "Enter" || event.isComposing || event.keyCode === 229) return;
  if (event.shiftKey) return;
  event.preventDefault();
  if (event.altKey) document.execCommand("insertText", false, "\n");
  else giveOrder();
});
$("#give").addEventListener("click", giveOrder);

/* ---------- Details on hover and on focus ---------- */

let hovering = 0;
function peek(id) {
  if (ui.member?.isPinned || ui.member?.id === id) return;
  ui.member = id ? { id, isPinned: false } : null;
  drawDetails();
}
const peekAfter = (delay, id) => {
  clearTimeout(hovering);
  hovering = setTimeout(() => peek(id), delay);
};
$("#court").addEventListener("pointerover", (event) => {
  const body = event.target.closest(".body");
  if (body) peekAfter(ui.member ? 0 : 90, body.dataset.value);
  else if (event.target.closest("#details")) clearTimeout(hovering);
  else peekAfter(220, null);
});
$("#court").addEventListener("pointerleave", () => peekAfter(0, null));
$("#bodies").addEventListener("focusin", ({ target }) => {
  if (!isRefocusing && target.matches(":focus-visible")) peek(target.dataset.value);
});
$("#bodies").addEventListener("focusout", ({ relatedTarget }) => {
  if (!$("#details").contains(relatedTarget)) peek(null);
});

document.addEventListener("pointerdown", (event) => {
  usesKeys = false;
  const { target } = event;
  if (!target.closest("button, input, textarea, summary, select, a")) hadFocus = false;
  if (ui.member && !target.closest("#details, .body")) {
    ui.member = null;
    draw();
  }
  // The empty part of the top strip stands in for the title bar.
  const isStrip = event.clientY < 44 && target.matches("#sky, #bar, #bar *, #page > header, #page > header *, #setup") && !target.closest("button");
  if (isStrip && event.button === 0) {
    event.preventDefault();
    post("titleBarPressed", { clicks: event.detail });
  }
});

/* ---------- Keys ---------- */

/** Closes what is in front, one thing at a time. */
function escapeKey() {
  if (ui.dialog) ui.dialog = null;
  // The first Escape clears what is typed in Find a setting; the next leaves the settings.
  else if (ui.page && document.activeElement?.id === "find-setting" && ui.findQuery) ui.findQuery = "";
  else if (ui.page) ui.page = null;
  else if (ui.member) {
    const { id } = ui.member;
    if ($("#details").contains(document.activeElement)) withKey(`showDetails:${id}`)?.focus();
    // The focus may have brought them out again; Escape puts them away.
    ui.member = null;
  } else if (ui.card) ACTIONS.closeCard();
  else return false;
  return true;
}

/** Keeps Tab inside the dialog. */
function turnInDialog(isBackwards) {
  const buttons = [...$("#scrim").querySelectorAll("button")];
  const next = buttons.indexOf(document.activeElement) + (isBackwards ? -1 : 1);
  buttons.at(next % buttons.length).focus();
}

/** The keys the menu bar does not have. Its own commands come through `runCommand`. */
document.addEventListener("keydown", (event) => {
  usesKeys = true;
  const { key, code, metaKey, altKey, shiftKey } = event;
  let isHandled = true;
  if (key === "Escape") isHandled = escapeKey();
  else if (key === "Tab" && ui.dialog) turnInDialog(shiftKey);
  else if (ui.page && !ui.dialog && !metaKey && !altKey && !event.ctrlKey && !shiftKey && key.startsWith("Arrow")) isHandled = arrowInPage(key);
  else if (ui.page && !ui.dialog && key === "Enter" && event.target.id === "find-setting") {
    const first = findSettings(ui.findQuery)[0];
    if (first) ACTIONS.goToSetting(`${first.page}/${first.id}`);
  } else if (ui.page && !ui.dialog && metaKey && code === "KeyF") $("#find-setting").focus();
  else if (metaKey && altKey && code === "Digit1" && showsCourt()) ACTIONS.toggleActivity();
  else if (metaKey && altKey && code === "Digit2" && showsCourt()) ACTIONS.toggleOrders();
  else if (metaKey && shiftKey && code === "KeyC" && !ui.page && !ui.dialog && recordOf(ui.card)?.report) ACTIONS.copyReport(ui.card);
  else isHandled = false;
  if (!isHandled) return;
  event.preventDefault();
  draw();
});

/* ---------- Start ---------- */

const prefersStillness = matchMedia("(prefers-reduced-motion: reduce)");
function setStillness() {
  const isStill = ui.isHeld || prefersStillness.matches;
  $("#app").classList.toggle("still", isStill);
  Scene.still(isStill);
}
prefersStillness.addEventListener("change", setStillness);

Scene.start($("#sky"), $("#bodies"), placeOverlay);
setStillness();
new ResizeObserver(() => {
  if (!court.isLoaded) return;
  if (isNarrow() && ui.showsActivity && ui.showsOrders) ui.showsActivity = false;
  draw();
}).observe($("#app"));
// The म at the centre is drawn with a font that may come after the first picture.
document.fonts.ready.then(() => court.isLoaded && draw());
post("ready");
