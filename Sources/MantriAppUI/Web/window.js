"use strict";
/* The window at work: what the King has open, what each button and key does,
   and the way to and from the app that holds this page.

   The page is a client of the court like any other. Events come in through
   `receive` and commands go out through `send`, both as the JSON that Swift's
   JSONEncoder makes of CourtEvent and CourtCommand. What only the app can do
   (the clipboard, Finder, the folder dialog, the menu bar) is asked for with a
   message of its own; WebCourt.swift lists them all. transport.js picks the
   way they travel: the Mac app, a Windows window, or a WebSocket. */

const ui = {
  card: null, // the order whose card is open, or MERGE_CARD and a task whose held work is on show
  cardOpener: null, // where the button it was opened from is, as placeOf gives it
  isCardFull: opensFull(), // whether the card fills the window: it opens at the size chosen on Settings > Appearance
  task: null, // the task to open in the card when it is next drawn
  page: null, // the settings page, one of PAGES
  pageOpener: null, // the same for the settings page
  findQuery: "", // what is typed in Find a setting
  sought: null, // the setting the King found, to bring into view at the next drawing
  general: null, // the Mac's own settings, as the app last said: see MacSettings.swift
  refusals: {}, // what the court said of a setting just changed, by the key of its control
  saving: null, // {key, until}: the setting whose answer from the court is awaited
  dialog: null, // {kind: "deleteOrder", "removeKept", "discardWork", "closeTask", "resetKeys", "unsentChoices", "deleteAllContent", "resetEverything" or "sleepCard", id}
  dialogOpener: null,
  search: null, // {typed, chosen, told}: the command search (⌘K), while it is open
  member: null, // {id, isPinned}: whose details are out
  showsActivity: false, // the King opened the Activity panel; without room for it, it is folded (panelsOpen, draw.js)
  showsOrders: false,
  lastPanel: null, // the corner panel opened last, which stays open when there is room for only one
  isHeld: false, // the King has asked the court to hold still
  draft: "", // what is in the order box; typing.js keeps it through a restart
  waitsToGo: false, // the draft was given while the court was starting, and goes once it can
  unread: [], // orders that ended while the King was busy elsewhere
  lastEnded: null,
  opened: {}, // tasks, lines and forms whose details are open, by id
  cardTask: null, // the task whose own work the card shows, in place of the report
  cardTaskIsInner: false, // it was opened from inside the card, so Escape goes back to the order, not out
  taskTab: null, // the tab a task's record shows: Info, Activity, Timeline or History (record.js)
  replies: {}, // what is written in a card's reply box and not yet sent, by where it goes (see replyTarget)
  replyError: null, // {key, reason}: why the court refused the last reply
  replyMoved: null, // {key, said}: words written for a member that the follow-up box took over, and the note saying so
  echoes: [], // the King's last words on cards, newest last (see echoRow)
  foldsThread: false, // the King has folded the proceedings beside a card into its head (⌥⌘3, or the key the King gave it: keys.js)
  reads: false, // the open card is read as its chronicle: the whole exchange, in full, by day (⌃⌘3; thread.js); drawCard ends it once no card is open
  decisionsOnly: false, // the chronicle shows only what the King was asked to decide
  givenAgain: new Set(), // orders that came to nothing and were given to MANTRI again, until the follow-up comes
  readsWhole: null, // the order whose whole word from MANTRI is open above the order box (exchange.js)
  answered: new Map(), // held work the King has said to merge or discard, until the court has done it: id → "merge" or "discard"
  puttingBack: new Set(), // kept work the King has asked to put back on a Merge card: its card opens once it is there; let go if the court says it is still kept
  showsChanges: {}, // held work whose changes are open, line by line, on its Merge card, by task id
  askedChanges: new Set(), // held work whose changes have been asked of the court and have not come
  askedTaskChanges: new Map(), // tasks whose changes, for their record's Files tab, have been asked of the court and have not come, with what the task was then
  askedReview: new Set(), // held work the King asked ACHARYA to review, until the court says it has begun or why not
  deliveryNotes: [], // tasks whose work the court merged on its own in this launch, not yet read, oldest first
  kingsSteps: [], // tasks merged in this launch whose approved plan left steps only the King can do, not yet marked done, oldest first
  answers: {}, // what is chosen on each open question's card and not yet sent, by question id (see draftOf)
  sentAnswers: {}, // answers sent and not yet taken, by question id: the words written with each, to go back if refused
  answerError: null, // {questionID, reason}: why the court refused the last answer, or why it cannot be sent
  ended: {}, // questions withdrawn while open in this launch, whose ended cards stay in view until the King dismisses them, by id
  activeQuestion: null, // the question the card's keys act on, when the card shows more than one
  aside: {}, // what was kept for later, by its key in the stack: the stamp it had then (see waitingItems)
  seen: {}, // what the King has seen on a card, the same way
  showsAside: false, // the fold of what was kept for later is open
  sleeping: { ...(window.launchSleeping || {}) }, // cards put to sleep, by key in the stack: {stamp, until, title, pill, kind, orderID, persona}; the app keeps them (sleep.js)
  back: {}, // cards that came back from sleep, by key: the stamp each came back with
  showsAsleep: false, // the fold of what sleeps is open
  sleepError: null, // why the time picked in the sleep dialog was not taken
  front: null, // the key, in the stack, of the card in front
  slide: null, // "next" or "previous": the card in front came by paging, and slides in from that side
  freshCard: null, // the card in front came there with something new on it, and says New (notify.js)
  cameUnread: null, // the order whose card was just opened from a report not yet read: it comes to the front New
  isAway: false, // the app is in the background or its window in the Dock: nothing is seen meanwhile (notify.js)
  pastCard: null, // the past card being read again on the open card: "report:" or "ask:" and its id (see reading.js)
  cardFind: null, // {orderID, query, at, count, reveal}: Find in this card, while it is open
  change: -1, // the part that changed last brought into view by Show what changed
  toPastCards: false, // the past cards are to be brought into view at the next drawing
  showsWhatChanged: false, // Help > What Changed asked for the note of this version's changes again (welcome.js)
  focusNote: null, // the note to give the focus to at the next drawing, by its id (welcome.js)
};

/** What `ui.card` holds, before a task's id, while that task's held work is on show. */
const MERGE_CARD = "merge:";
/** The same, while what was delivered of a task's work is on show. */
const DELIVERY_CARD = "delivered:";

/* ---------- To and from the app ---------- */

const post = Transport.post;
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
  // A dialog, or a file open in the viewer, stands in front of everything.
  if (!court.isLoaded || ui.dialog || sent.view) return [];
  // The search stands in front of everything; its own key closes it.
  if (ui.search) return ["commandSearch"];
  if (!showsCourt()) return ["tools", "commandSearch", "terminal"];
  const commands = ["tools", "commandSearch", "newOrder", "orderBox", "terminal", "tour", "whatChanged"];
  // A later feature is not there until the court has finished a few tasks (welcome.js).
  if (hasFeature("findPastWork")) commands.push("findPastWork");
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
let toldHidden = "";
function tellMenu() {
  const hidden = hiddenCommands();
  if (toldHidden !== String(hidden)) {
    toldHidden = String(hidden);
    post("hideCommands", { _0: hidden });
  }
  const commands = usableCommands();
  if (told === String(commands)) return;
  told = String(commands);
  post("menuChanged", { _0: commands });
}

/** Does what a command in the menu bar says. */
function runCommand(name) {
  if (!usableCommands().includes(name)) return;
  if (name !== "findPastWork") closeFinder();
  if (name === "tools") ACTIONS.openPage("tools");
  if (name === "keptFolders") ACTIONS.openPage("kept");
  if (name === "findPastWork") ACTIONS.findPastWork();
  if (name === "chooseFolder") ACTIONS.chooseFolder();
  if (name === "stopOrder") ACTIONS.stopOrder(orderToStop().order.id);
  if (name === "terminal") ACTIONS.toggleTerminal();
  if (name === "commandSearch") toggleSearch();
  if (name === "tour") takeTour();
  if (name === "whatChanged") showWhatChanged();
  const toBox = name === "newOrder" || name === "orderBox";
  if (toBox) Object.assign(ui, { page: null, card: null, cardOpener: null, member: null });
  draw();
  if (toBox) $("#order-text").focus();
}

/** Opens an order's card, as a click on its notification asks. A question being asked is left to be answered first.
    The finder is closed, so the card is in front rather than behind it, and the focus stays with the card. */
function showOrder(id) {
  if (!court.isLoaded) return false;
  if (!recordOf(id) || ui.dialog) return true;
  if (ui.search) closeSearch(false);
  closeFinder();
  finder.opener = null;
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
  caption("Order received");
}

function taskChanged(task) {
  if (task.status === "running") fly("mid", task.id);
  else fly(task.id, "mid", true);
  // The first work an order hands out sends rings through the court.
  if (task.status === "running" && recordOf(task.orderID)?.delegations.length === 1) Scene.ripple();
  const words = { running: "is at work", completed: "handed the work back", failed: "did not finish", stopped: "was stopped" };
  tell(`${nameOf(task.persona)} ${words[task.status]}: ${task.summary}`);
  taskCaption(task);
  if (task.status === "failed") workFailed(recordOf(task.orderID), task);
}

function orderEnded(record) {
  const { id, status, text } = record.order;
  ui.lastEnded = id;
  Scene.pulse({ failed: "fail", stopped: "stop", setAside: "stop" }[status]);
  tell(
    `${{ reported: "MANTRI has reported on", failed: "The order failed", stopped: "The order was stopped", setAside: "The order was set aside" }[status]}: ${text}`,
  );
  caption({ reported: "Report ready", failed: "The order failed", stopped: "Order stopped", setAside: "Order set aside" }[status]);
  // A report or a failure waits on the King; an order the King stopped or set aside does not.
  if (status !== "stopped" && status !== "setAside") chime("waiting");
  if (status === "failed") workFailed(record, null);
  if (status === "failed") bringCard(id);
}

/** The card was brought by the court, not opened from a button. MANTRI's own answer to what the King
    asked, with no work given out, is not: it is part of the talk above the order box (see isTalk). */
function reportCarried(record) {
  fly("mid", "doot", true);
  cardRevised(record);
  if (isTalk(record)) keepInTalk(record);
  else bringCard(record.order.id);
}

/** Whether an order is talk: the King said something in the order box and MANTRI answered it
    without giving out any work. Its answer belongs in the talk, never on a card that rises by itself.
    A reply given on talk (an answer pressed or typed under MANTRI's word there) is talk too, while it
    gives out no work. */
function isTalk(record) {
  const seen = new Set();
  for (let r = record; r && !seen.has(r.order.id); r = recordOf(r.order.followUpOf)) {
    if (r.delegations.length) return false;
    if (!r.order.followUpOf) return true;
    seen.add(r.order.id);
  }
  return false;
}

/** MANTRI's answer stays in the talk above the order box. Only while something covers the talk is
    it also said to be ready, over what covers it, so that it is not missed. */
function keepInTalk(record) {
  const { id } = record.order;
  const isCovered = ui.card || ui.page || ui.dialog || finder.isOpen || ui.search;
  if (isCovered && ui.card !== id && !isInThreadOf(ui.card, id)) ui.unread = [...ui.unread.filter((u) => u !== id), id];
  draw();
}

function stallFlagged() {
  fly("sarathi", "mid");
  tell(stallWords(court.stalls));
  const quiet = court.stalls.at(-1);
  if (quiet) caption(`${nameOf(quiet.persona)} has gone quiet`);
}

/** Held work the King answered is gone from the list once the court has done what was asked; work still
    there could not be merged, and its card says why. */
function mergesChanged(before) {
  for (const [id, answer] of ui.answered) {
    if (mergeOf(id)) {
      if (mergeOf(id).problem) ui.answered.delete(id);
      continue;
    }
    ui.answered.delete(id);
    if (!before.some((m) => m.delegationID === id)) continue;
    toast(answer === "merge" ? "Merged into your folder" : "Not merged; kept under Kept folders");
    caption(answer === "merge" ? "Merged" : "Kept aside, not merged");
    if (answer === "merge") chime("merged");
  }
  if (court.waitingMerges.length > before.length) {
    const merge = court.waitingMerges.at(-1);
    tell(`Work is ready to merge: ${merge.summary}`);
    caption(`${nameOf(merge.persona)}'s work is ready to merge`);
  }
  // Kept work the King asked to merge is on its card now: the card opens, for Seal and merge.
  for (const id of ui.puttingBack) {
    if (!mergeOf(id)) continue;
    ui.puttingBack.delete(id);
    ACTIONS.openMerge(id);
  }
  reviewsChanged(before);
  // Changes on show that were of work told again are read again.
  for (const id of Object.keys(ui.showsChanges)) {
    if (!mergeOf(id)) delete ui.showsChanges[id];
    else if (ui.showsChanges[id]) readChanges(id);
  }
}

/** A review asked for has begun, or could not; one that was under way has ended, and its card is told afresh. */
function reviewsChanged(before) {
  for (const merge of court.waitingMerges) {
    const was = before.find((m) => m.delegationID === merge.delegationID)?.review;
    const now = merge.review;
    if (now && JSON.stringify(now) !== JSON.stringify(was)) ui.askedReview.delete(merge.delegationID);
    if (was?.state === "underway" && now && now.state !== "underway") {
      const who = nameOf(now.reviewer);
      tell(now.state === "given" ? `${who} has reviewed: ${merge.summary}` : `${who}'s review did not finish: ${merge.summary}`);
    }
  }
  for (const id of ui.askedReview) if (!mergeOf(id)) ui.askedReview.delete(id);
}

/** Asks the court for what held work changes, line by line, unless it is here or on its way. */
function readChanges(id) {
  if (court.heldChanges[id] || ui.askedChanges.has(id)) return;
  ui.askedChanges.add(id);
  send({ readHeldChanges: { delegationID: id } });
}

/** The court's answer came. One read before the work was told again is asked for again. */
function changesRead(id) {
  ui.askedChanges.delete(id);
  if (ui.showsChanges[id] && mergeOf(id)) readChanges(id);
}

/** A task's work was delivered. Work the court merged on its own, with no Merge card, is told of
    with a note of the same facts, for the King to read. */
function delivered(task) {
  const { way, byKing } = task.delivery;
  if (way !== "merged") return;
  const yours = kingsStepsOf(task).length;
  const left = yours ? ` ${yours === 1 ? "One step is" : `${yours} steps are`} left for you to do.` : "";
  if (yours) ui.kingsSteps.push(task.id);
  if (!byKing) ui.deliveryNotes.push(task.id);
  if (!byKing || yours) tell(`${byKing ? "Merged" : "Merged on its own"}: ${task.summary}.${left}`);
}

function orderForgotten(orderID) {
  if (ui.card === orderID) ui.card = null;
  if (ui.front && !waitingItems().some((i) => i.key === ui.front)) ui.front = null;
  if (ui.lastEnded === orderID) ui.lastEnded = null;
  ui.unread = ui.unread.filter((id) => id !== orderID);
  ui.echoes = ui.echoes.filter((e) => e.orderID !== orderID);
  ui.deliveryNotes = ui.deliveryNotes.filter(taskOf);
  ui.kingsSteps = ui.kingsSteps.filter(taskOf);
}

/** Opens the card of an order that has ended, or says so quietly if the King is in the middle of something. */
function bringCard(orderID) {
  const bring = () => {
    // An order whose card is open, or that follows it up, is seen in that card.
    if (!recordOf(orderID) || ui.card === orderID || isInThreadOf(ui.card, orderID)) return;
    // A report that comes while the King is away waits with the rest, new, until the King is back (notify.js).
    const isBusy = ui.card || ui.draft || ui.page || ui.dialog || ui.member || finder.isOpen || ui.search || ui.isAway;
    if (isBusy) ui.unread = [...ui.unread.filter((id) => id !== orderID), orderID];
    else Object.assign(ui, { card: orderID, cardOpener: null });
    draw();
  };
  // The letter is seen to be carried first.
  if (Scene.isStill || document.hidden) bring();
  else setTimeout(bring, 1300);
}

/* ---------- Drawing ---------- */

/** Asks for the activity of the order on show when it is not held, and for that of each
    follow-up in the open card's thread, so what was said on them is there when the card is reopened. */
function loadActivity() {
  const record = orderOnShow();
  if (!record) return;
  const ask = (id) => {
    if (court.askedFor.has(id)) return;
    court.askedFor.add(id);
    send({ loadOrder: { orderID: id } });
  };
  // The order on show is loaded even if a thread holds it, so that it is the loaded order.
  if (record.order.id !== court.loadedOrderID) ask(record.order.id);
  const card = recordOf(ui.card);
  for (const r of card ? followUpsOf(card.order.id) : []) if (!holdsActivity(r)) ask(r.order.id);
}

let drawnBlocker = null;
function draw() {
  if (!court.isLoaded) return;
  sendWhenReady();
  forgetGoneReplies();
  keepReplies();
  loadActivity();
  drawnBlocker = orderBlocker();
  const takeBackGone = takeBackGoneUnderFocus();
  startTourIfDue();
  drawSetup();
  drawBar();
  drawNotices();
  drawPanels();
  drawTalk();
  drawCourt();
  drawDetails();
  drawCard();
  drawAllowance();
  drawPage();
  drawDialog();
  drawTerminal();
  drawFinder();
  drawWindowState();
  drawWelcome();
  drawSearch();
  // A figure and its task's row stay lit together across the drawing (watch.js).
  relink();
  for (const flight of flights) Scene.spark(...flight);
  flights = [];
  ringIfDue();
  keepFocus();
  // The way to take an order back went from under the focus: it goes to the box, and the reason is said.
  if (takeBackGone) {
    $("#order-text").focus({ preventScroll: true });
    tell(takeBackGone);
  }
  tellMenu();
}

setInterval(() => {
  if (document.hidden) return;
  tick();
  // A resting account frees up by the clock, with no event to say so.
  if (court.isLoaded && orderBlocker() !== drawnBlocker) draw();
  // The time left to take an order back counts down, and then says why it is gone (exchange.js).
  else if (court.isLoaded && takeBackMoves()) draw();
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
  if (finder.isOpen) return $("#finder-text");
  if (ui.page) return $("#page nav [aria-current=true]");
  if (ui.card) return readsChronicle() ? $("#card-chronicle") : $("#card-scroll");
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
  ...ALLOWANCE_ACTIONS,
  ...VIEWER_ACTIONS,
  // A panel folded for want of room opens when its heading is pressed, and the other folds in its place.
  toggleActivity() {
    if (panelsOpen().activity) ui.showsActivity = false;
    else [ui.showsActivity, ui.lastPanel] = [true, "activity"];
  },
  toggleOrders() {
    if (panelsOpen().orders) ui.showsOrders = false;
    else [ui.showsOrders, ui.lastPanel] = [true, "orders"];
  },
  zoomIn() {
    Scene.zoomIn();
  },
  zoomOut() {
    Scene.zoomOut();
  },
  zoomReset() {
    Scene.resetView();
  },
  findCommand() {
    toggleSearch();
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
  findPastWork() {
    openFinder();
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
    Object.assign(ui, { cardTask: taskID || null, cardTaskIsInner: false });
  },
  openCard(orderID) {
    if (ui.card !== orderID) ui.cardOpener = placeOf(pressed);
    if (ui.card !== orderID) Object.assign(ui, { cardTask: null, replyError: null, pastCard: null, cardFind: null, change: -1 });
    Object.assign(ui, { card: orderID, task: null, page: null, member: null });
    ui.cameUnread = ui.unread.includes(orderID) ? orderID : null;
    ui.unread = ui.unread.filter((id) => id !== orderID);
  },
  openMerge(delegationID) {
    ACTIONS.openCard(MERGE_CARD + delegationID);
  },
  openDelivery(delegationID) {
    ACTIONS.openCard(DELIVERY_CARD + delegationID);
    ui.deliveryNotes = ui.deliveryNotes.filter((id) => id !== delegationID);
  },
  dropDeliveryNote(delegationID) {
    ui.deliveryNotes = ui.deliveryNotes.filter((id) => id !== delegationID);
  },
  doneKingsSteps(delegationID) {
    ui.kingsSteps = ui.kingsSteps.filter((id) => id !== delegationID);
    if (ui.card === DELIVERY_CARD + delegationID) ACTIONS.closeCard();
    tell("Marked done. The steps stay listed on the task.");
  },
  toggleChanges(delegationID) {
    ui.showsChanges[delegationID] = !ui.showsChanges[delegationID];
    if (ui.showsChanges[delegationID]) readChanges(delegationID);
  },
  reviewWork(delegationID) {
    ui.askedReview.add(delegationID);
    send({ reviewWork: { delegationID } });
  },
  stopReview(delegationID) {
    send({ stopReview: { delegationID } });
  },
  mergeWork(delegationID) {
    ui.answered.set(delegationID, "merge");
    send({ mergeWork: { delegationID } });
  },
  discardWork(delegationID) {
    ui.answered.set(delegationID, "discard");
    send({ discardWork: { delegationID } });
  },
  closeCard() {
    // Choices made on the card and not yet sent are never left behind unasked (cards.js).
    if (asksBeforeClosing()) return;
    ACTIONS.shutCard();
  },
  /** Closes the card with no question asked. */
  shutCard() {
    // An ended order's tasks leave the court once its card has been read.
    if (ui.card === ui.lastEnded) ui.lastEnded = null;
    ui.card = null;
    ui.front = null;
    ui.cardTask = null;
    ui.replyError = null;
    ui.replyMoved = null;
    ui.isCardFull = opensFull(ui.isCardFull);
    Object.assign(ui, { pastCard: null, cardFind: null, change: -1 });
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
  setOrderAside(orderID) {
    send({ setOrderAside: { orderID } });
  },
  takeUpOrder(orderID) {
    send({ takeUpOrder: { orderID } });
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
    // The version on show: the newest, or the past one being read.
    copy(shownReport(recordOf(orderID)).text);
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
  putBackOnMergeCard(delegationID) {
    ui.puttingBack.add(delegationID);
    send({ putBackOnMergeCard: { delegationID } });
  },
  askToRemove(delegationID) {
    ui.dialog = { kind: "removeKept", id: delegationID };
  },
  askToMergeWithoutReview(delegationID) {
    ui.dialog = { kind: "mergeWithoutReview", id: delegationID };
  },
  askToDiscard(delegationID) {
    ui.dialog = { kind: "discardWork", id: delegationID };
  },
  askToClear(kind) {
    ui.dialog = { kind };
  },
  cancel() {
    ui.dialog = null;
  },
  confirm() {
    const { kind, id } = ui.dialog;
    ui.dialog = null;
    if (kind === "unsentChoices") return sendBeforeClosing(id);
    if (kind === "resetKeys") return resetKeys();
    if (kind === "deleteAllContent") return send({ deleteAllContent: {} });
    if (kind === "resetEverything") return send({ resetEverything: {} });
    if (kind === "discardWork") return ACTIONS.discardWork(id);
    if (kind === "mergeWithoutReview") {
      ui.answered.set(id, "merge");
      return send({ mergeWithoutReview: { delegationID: id } });
    }
    if (kind === "closeTask") send({ closeTaskAsDone: { delegationID: id } });
    else send(kind === "removeKept" ? { removeKeptWorktree: { delegationID: id } } : { deleteOrder: { orderID: id } });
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
  signIn(accountID) {
    send({ signIn: { accountID } });
  },
  signInToGitHub() {
    send({ signInToGitHub: {} });
  },
  checkGitHub() {
    send({ checkGitHub: {} });
  },
  runGitHubAction(actionID) {
    send({ runGitHubAction: { actionID } });
  },
  runGitHubActionForTask(actionID) {
    send({ runGitHubAction: { actionID, scope: "thisTask" } });
  },
  runGitHubActionStanding(actionID) {
    send({ runGitHubAction: { actionID, scope: "thisFolder" } });
  },
  declineGitHubAction(actionID) {
    send({ declineGitHubAction: { actionID } });
  },
};

Object.assign(ACTIONS, THREAD_ACTIONS, EXCHANGE_ACTIONS, FOLDER_ACTIONS, CARD_ACTIONS, STANDING_ACTIONS, MOTION_ACTIONS, APPEARANCE_ACTIONS, KEY_ACTIONS, READING_ACTIONS);

function copy(text) {
  post("copy", { _0: text });
  toast("Copied");
}

function giveOrder() {
  const text = ui.draft.trim();
  if (!text) return;
  if (orderBlocker()) {
    if (holdUntilReady()) draw();
    return;
  }
  ui.waitsToGo = false;
  ui.draft = "";
  const attachments = takeAttachments(text);
  send({ issueOrder: attachments ? { text, attachments } : { text } });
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
  // A button that cannot be used now only says why (draw.js button).
  if (pressed.dataset.off !== undefined) {
    tell(pressed.dataset.tip || "That cannot be used now.");
    pressed = null;
    return;
  }
  const isOpen = !!ui.dialog;
  ACTIONS[pressed.dataset.action](pressed.dataset.value);
  if (!isOpen && ui.dialog) ui.dialogOpener = placeOf(pressed);
  pressed = null;
  draw();
});

document.addEventListener("change", (event) => {
  // The window's own choice, kept by the app: the court has no say in it.
  if (event.target.dataset.sendKey !== undefined) {
    chooseSendKey(event.target.value);
    draw();
    return;
  }
  if (event.target.dataset.figureLabel !== undefined) {
    chooseFigureLabel(event.target.value);
    draw();
    return;
  }
  if (event.target.dataset.font !== undefined) {
    chooseFont(event.target.dataset.font, event.target.value);
    draw();
    return;
  }
  if (event.target.dataset.cardSize !== undefined) {
    chooseCardSize(event.target.value);
    draw();
    return;
  }
  if (event.target.dataset.merging !== undefined) {
    send({ setAskBeforeMerging: { asks: event.target.value === "on" } });
    return;
  }
  if (event.target.dataset.reviewing !== undefined) {
    send({ setReviewBeforeMerging: { reviews: event.target.value === "on" } });
    return;
  }
  // A menu's choice is sent at once; what is typed in a field is not, until its form is.
  if (event.target.matches("#page select[data-key]")) awaitAnswer(event.target.dataset.key);
  if (event.target.dataset.steps !== undefined) {
    send({ setStepMode: { mode: event.target.value } });
    return;
  }
  if (event.target.dataset.stepRule !== undefined) {
    send({ setStepRule: { kind: event.target.dataset.stepRule, rule: event.target.value } });
    return;
  }
  if (event.target.dataset.decisions !== undefined) {
    send({ setDecisionMode: { mode: event.target.value } });
    return;
  }
  if (event.target.dataset.keepFor !== undefined) {
    const days = event.target.value;
    send({ setKeepFor: days ? { days: Number(days) } : {} });
    return;
  }
  if (event.target.dataset.accountFor !== undefined) {
    const { accountFor: use, tool: backend } = event.target.dataset;
    const command = { backend, use };
    if (event.target.value) command.accountID = event.target.value;
    send({ chooseAccount: command });
    return;
  }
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
  if (form.dataset.form) return submitStanding(form);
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
  if (event.altKey) {
    event.preventDefault();
    document.execCommand("insertText", false, "\n");
  } else if (givesOrder(event)) {
    event.preventDefault();
    giveOrder();
  }
  // Any other Return makes a new line, as the box itself does.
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

/** Closes what is in front, one thing at a time: a tip, a dialog, the settings,
    a member's details, the corner panel the focus is in, and then the card. */
function escapeKey() {
  if (Tip.dismiss()) return true;
  const panel = document.activeElement.closest("#activity.open, #orders.open");
  const toggle = { activity: "toggleActivity", orders: "toggleOrders" }[panel?.id];
  if (ui.search) closeSearch();
  else if (ui.dialog?.kind === "tour") endTour();
  else if (ui.dialog) ui.dialog = null;
  // The first Escape clears what is typed in Find a setting; the next leaves the settings.
  else if (ui.page && document.activeElement?.id === "find-setting" && ui.findQuery) ui.findQuery = "";
  else if (ui.page) ui.page = null;
  else if (ui.member) {
    const { id } = ui.member;
    if ($("#details").contains(document.activeElement)) withKey(`showDetails:${id}`)?.focus();
    // The focus may have brought them out again; Escape puts them away.
    ui.member = null;
  } else if (toggle) {
    // The focus goes to the button that opened the panel, which stays when it closes.
    withKey(`${toggle}:`, panel)?.focus();
    ACTIONS[toggle]();
  } else if (ui.cardFind && ui.card) closeFind();
  else if (ui.pastCard && ui.card) ui.pastCard = null;
  else if (ui.cardTask && ui.cardTaskIsInner) ui.cardTask = null;
  else if (ui.card) ACTIONS.closeCard();
  else return false;
  return true;
}

/** Keeps Tab inside the dialog. */
function turnInDialog(isBackwards) {
  const buttons = [...$("#scrim").querySelectorAll("button, input")];
  const next = buttons.indexOf(document.activeElement) + (isBackwards ? -1 : 1);
  buttons.at(next % buttons.length).focus();
}

/** Runs the command whose keys were pressed (keys.js). False when it cannot run now, so the key goes on its way. */
function runKeys(command) {
  if (ui.dialog) return command === "nextRegion" || command === "previousRegion";
  if (KEY_COMMAND[command].menu) {
    if (!usableCommands().includes(command)) return false;
    runCommand(command);
    return true;
  }
  if (command === "nextRegion" || command === "previousRegion") moveRegion(command === "nextRegion" ? 1 : -1);
  else if (command === "toggleActivity" || command === "toggleOrders") {
    if (!showsCourt()) return false;
    ACTIONS[command]();
  } else if (command === "zoomIn" || command === "zoomOut" || command === "zoomReset") {
    if (!showsCourt() || ui.card || ui.page) return false;
    ACTIONS[command]();
  } else if (command === "copyReport") {
    if (ui.page || !shownReport(recordOf(ui.card))) return false;
    ACTIONS.copyReport(ui.card);
  } else if (command === "toggleThread") {
    if (!canFoldThread()) return false;
    ACTIONS.toggleThread();
  } else if (command === "hold") ACTIONS.hold();
  else return cardCommand(command);
  return true;
}

const LIST_KEYS = new Set(["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End"]);

/** The window's keys. The menu bar's commands have keys there too, which come through `runCommand`
    when the page leaves a key alone. */
document.addEventListener("keydown", (event) => {
  usesKeys = true;
  const { key, code, metaKey, altKey, ctrlKey, shiftKey } = event;
  const command = boundCommand(event);
  const isPlain = !metaKey && !altKey && !ctrlKey && !shiftKey;
  let isHandled = true;
  if (key === "Escape") isHandled = escapeKey();
  else if (command === "commandSearch") isHandled = toggleSearch();
  else if (ui.search) isHandled = false;
  else if (key === "Tab" && ui.dialog) turnInDialog(shiftKey);
  else if (command) isHandled = runKeys(command);
  else if (ui.page && !ui.dialog && isPlain && key.startsWith("Arrow")) isHandled = arrowInPage(key) || moveInList(key);
  else if (ui.page && !ui.dialog && key === "Enter" && event.target.id === "find-setting") {
    const first = findSettings(ui.findQuery)[0];
    if (first) ACTIONS.goToSetting(`${first.page}/${first.id}`);
  } else if (ui.page && !ui.dialog && metaKey && code === "KeyF") $("#find-setting").focus();
  else if (metaKey && ctrlKey && !altKey && !shiftKey && /^Digit[1-3]$/.test(code)) ACTIONS.showView(shownViews()[Number(code.slice(5)) - 1]?.id);
  else if (isPlain && LIST_KEYS.has(key)) isHandled = moveInList(key);
  else if (isPlain && (key === "PageUp" || key === "PageDown")) isHandled = pageTheCard(key);
  else isHandled = cardKey(event) || readingKey(event);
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
  // The top bar says when it is the Mac that asks for it (motion.js).
  if (court.isLoaded) drawBar();
}
prefersStillness.addEventListener("change", setStillness);

Scene.start($("#sky"), $("#bodies"), placeOverlay);
// Pointing at a task on the court, or reaching it by keyboard, lights the lines that meet it; its tip names both ends (draw.js).
for (const [kind, isOn] of [["pointerover", true], ["pointerout", false], ["focusin", true], ["focusout", false]]) {
  $("#bodies").addEventListener(kind, (event) => {
    const body = event.target.closest?.("[data-body]");
    if (body) Scene.point(isOn ? body.dataset.body : null);
  });
}
setStillness();
// A panel folds while the window is too narrow for it, and opens again when it is wide enough (panelsOpen, draw.js).
new ResizeObserver(() => court.isLoaded && draw()).observe($("#app"));

/* ---------- Dragging the court about, and drawing it larger or smaller ---------- */

// Dragged by its empty part; the top strip stays the window's title bar.
$("#sky").addEventListener("pointerdown", (event) => {
  if (event.button !== 0 || event.clientY < 44) return;
  const sky = event.currentTarget;
  let [x, y] = [event.clientX, event.clientY];
  sky.setPointerCapture(event.pointerId);
  sky.classList.add("dragging");
  const move = (e) => {
    Scene.panBy(e.clientX - x, e.clientY - y);
    [x, y] = [e.clientX, e.clientY];
  };
  const end = () => {
    sky.classList.remove("dragging");
    sky.removeEventListener("pointermove", move);
    sky.removeEventListener("pointerup", end);
    sky.removeEventListener("pointercancel", end);
  };
  sky.addEventListener("pointermove", move);
  sky.addEventListener("pointerup", end);
  sky.addEventListener("pointercancel", end);
});
// A pinch on the trackpad, or Control and the scroll wheel, draws it larger or smaller round the pointer;
// two fingers moving on the trackpad drag it.
$("#court").addEventListener(
  "wheel",
  (event) => {
    if (!event.target.closest("#sky, #bodies") || $("#court").classList.contains("covered")) return;
    event.preventDefault();
    if (event.ctrlKey) Scene.zoomBy(Math.exp(-event.deltaY / 100), { x: event.clientX, y: event.clientY });
    else Scene.panBy(-event.deltaX, -event.deltaY);
  },
  { passive: false },
);
// A figure reached by the keyboard while the court is drawn large and out of sight is brought into the room.
$("#bodies").addEventListener("focusin", ({ target }) => {
  const body = target.closest?.("[data-body]");
  if (!body) return;
  const box = body.getBoundingClientRect();
  const room = Scene.area;
  const dx = Math.max(0, room.x - box.left) - Math.max(0, box.right - (room.x + room.w));
  const dy = Math.max(0, room.y - box.top) - Math.max(0, box.bottom - (room.y + room.h));
  if (dx || dy) Scene.panBy(dx, dy);
});
let pinched = 1;
$("#court").addEventListener("gesturestart", (event) => {
  event.preventDefault();
  pinched = 1;
});
$("#court").addEventListener("gesturechange", (event) => {
  event.preventDefault();
  Scene.zoomBy(event.scale / pinched, { x: event.clientX, y: event.clientY });
  pinched = event.scale;
});
// The म at the centre is drawn with a font that may come after the first picture.
document.fonts.ready.then(() => court.isLoaded && draw());
if (keysLetGo) post("setKeys", { keys: { ...keyChanges } });
// Only once the files after this one have run too: the Mac starts sending the court's news on "ready",
// and until typing.js has run the order box has neither its words nor the keyboard.
document.addEventListener("DOMContentLoaded", () => post("ready"), { once: true });
