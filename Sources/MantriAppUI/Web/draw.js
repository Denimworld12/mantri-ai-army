"use strict";
/* Draws the court, the order box, the two corner panels and an order's card
   from `court` (state.js) and `ui` (window.js). Each region is HTML put in place
   only when it has changed, so the keyboard focus, a selection and a scroll
   position stay where they are. Everything that did not come from this folder
   is escaped on its way into the HTML. */

const $ = (selector) => document.querySelector(selector);

/* ---------- Small parts ---------- */

/** Replaces a region when its HTML has changed. The focus, the scroll positions and what is typed inside it are kept. */
function put(target, html) {
  const el = typeof target === "string" ? $(target) : target;
  if (el.drawnHTML === html) return false;
  const active = el.contains(document.activeElement) ? document.activeElement.dataset.key : null;
  const scrolls = [...el.querySelectorAll("[data-scroll]")].map((s) => [s.dataset.scroll, s.scrollTop]);
  const typed = [...el.querySelectorAll("input")].map((i) => [i.dataset.key, i.value]);
  el.innerHTML = html;
  el.drawnHTML = html;
  tick(el);
  for (const [key, value] of typed) {
    const input = withKey(key, el);
    if (input) input.value = value;
  }
  for (const [name, top] of scrolls) {
    const scroll = el.querySelector(`[data-scroll="${name}"]`);
    if (scroll) scroll.scrollTop = top;
  }
  if (active) refocus(withKey(active, el));
  return true;
}
const withKey = (key, within = document) => within.querySelector(`[data-key="${CSS.escape(key)}"]`);

/** True while the focus is put back where it was, which is not the King moving it. */
let isRefocusing = false;
function refocus(el) {
  isRefocusing = true;
  el?.focus({ preventScroll: true });
  isRefocusing = false;
}

/** Puts a row of buttons in place, each with its own `data-key`. One that has
    changed is changed where it stands, and the rest are left alone, so the
    button with the focus keeps it and a screen reader is not told of it again
    when only another one changed. Its own style is the scene's, and is kept. */
function putEach(target, parts) {
  const el = typeof target === "string" ? $(target) : target;
  const html = parts.join("");
  if (el.drawnHTML === html) return false;
  el.drawnHTML = html;
  const old = new Map([...el.children].map((child) => [child.dataset.key, child]));
  const shaper = document.createElement("template");
  const wanted = parts.map((part) => {
    shaper.innerHTML = part;
    const made = shaper.content.firstElementChild;
    const was = old.get(made.dataset.key);
    if (!was) return Object.assign(made, { drawnHTML: part, drawnInside: made.innerHTML });
    if (was.drawnHTML !== part) {
      for (const { name, value } of made.attributes) if (name !== "style" && was.getAttribute(name) !== value) was.setAttribute(name, value);
      for (const { name } of [...was.attributes]) if (name !== "style" && !made.hasAttribute(name)) was.removeAttribute(name);
      if (was.drawnInside !== made.innerHTML) was.innerHTML = made.innerHTML;
      Object.assign(was, { drawnHTML: part, drawnInside: made.innerHTML });
    }
    return was;
  });
  const active = el.contains(document.activeElement) ? document.activeElement : null;
  for (const child of [...el.children]) if (!wanted.includes(child)) child.remove();
  wanted.forEach((node, i) => {
    if (el.children[i] !== node) el.insertBefore(node, el.children[i] || null);
  });
  tick(el);
  if (active?.isConnected && document.activeElement !== active) refocus(active);
  return true;
}

/** A button that does `action` (an entry of ACTIONS) to `value`. `label` is HTML; `name` is read aloud in its place; `tip` is a fact the name or the label already says.
    `off` is why it cannot be used now: it stays where the pointer and the focus reach it, does nothing when pressed but say why,
    and shows why just above itself (access.js), in place of its tip. A button is never plainly disabled with no reason given. */
function button(action, value, label, { look = "button", name, tip, more = "", off = "" } = {}) {
  const v = escape(value ?? "");
  // Off, it is named with why, after its own name or the words it shows.
  const said = off ? `${name || labelWords(label)}. ${off}` : name;
  const spoken = said ? ` aria-label="${escape(said)}"` : "";
  // Shown on hover and on the keyboard's focus (access.js); the name or the label says it too.
  const fact = off || tip;
  const shown = fact ? ` data-tip="${escape(fact)}"` : "";
  const isOff = off ? ' aria-disabled="true" data-off' : "";
  return `<button class="${look}" data-action="${action}" data-value="${v}" data-key="${action}:${v}"${spoken}${shown}${isOff} ${more}>${label}</button>`;
}
const labelShaper = document.createElement("template");
/** The words an HTML label shows, as plain text. */
function labelWords(html) {
  labelShaper.innerHTML = html;
  return labelShaper.content.textContent.replace(/\s+/g, " ").trim();
}
/* ---------- What asks something of the King always has a way to answer ---------- */

/** Whether a control in `el` can be used now. */
const hasEnabledControl = (el) => !!el.querySelector("button:not([disabled]):not([data-off]), input:not([disabled]), textarea:not([disabled])");

/** What is said in place of an ask that has nothing to press, with a way on. */
function brokenAsk(why) {
  const way = ui.card ? button("closeCard", "", "Close this card", { look: "button small" }) : button("toggleOrders", "", "Open the orders", { look: "button small" });
  return `<section class="ask broken" role="alert" data-key="broken-ask"><p class="red">${ICONS.warning} This could not show its buttons: ${escape(why)}</p><p class="note">Answer in your own words${ui.card ? " in the box below" : " in the order box"}, or put it down.</p><div class="actions"><span class="spacer"></span>${way}</div></section>`;
}

/* ---------- A card too long to lay out, or one that fails to be ---------- */

/** Past this many characters, a card's words are shown as they came, not laid out: laying out words that long holds the window still. */
const LAYOUT_LIMIT = 200_000;

/** The HTML `make` lays out of a card's `words`; or those words as plain text, with a short note, when they are past
    LAYOUT_LIMIT or laying them out fails. The King can always read what a card says. */
function laidOutOrPlain(make, words, attrs = "") {
  if (words.length > LAYOUT_LIMIT) return shownPlain(words, "This is too long to lay out, so it is shown as plain text.", attrs);
  try {
    return make();
  } catch (error) {
    console.error(error);
    return shownPlain(words, "This could not be laid out, so it is shown as plain text.", attrs);
  }
}

/** `text` laid out as prose by `lay` (richMarkdown unless told), in a `.prose` box carrying `attrs`; or, past
    LAYOUT_LIMIT or when laying it out fails, the same words as plain text with a short note (laidOutOrPlain).
    `folder` is the working folder the words were written in, where the task keys they name are looked up;
    left out, it is the open card's (markdown.js readingFolder). */
function proseOrPlain(text, { lay = richMarkdown, attrs = "", folder } = {}) {
  return laidOutOrPlain(() => `<div class="prose"${attrs}>${lay(text, folder)}</div>`, text, attrs);
}

function shownPlain(words, note, attrs = "") {
  return `<div class="plain-card"${attrs}><p class="note plain-why" role="note">${ICONS.warning} ${note}</p>${words ? `<pre class="plain-words">${escape(words)}</pre>` : ""}</div>`;
}

/** Draws a part that asks something of the King. If it cannot be drawn, it says so and offers
    a way on, so the King never faces an empty card. */
function askingPart(make) {
  try {
    return make();
  } catch (error) {
    console.error(error);
    return brokenAsk(String(error?.message || error));
  }
}

/** Every ask in `el` (a member's question, a GitHub action, MANTRI's own question) has something
    to press; one that has none is said to be broken, with a way on, instead of being shown empty. */
function markUnanswerable(el) {
  for (const ask of el?.querySelectorAll(".decision, .ask:not(.broken)") || []) {
    if (hasEnabledControl(ask) || ask.nextElementSibling?.classList.contains("broken")) continue;
    ask.insertAdjacentHTML("afterend", brokenAsk("nothing on it can be pressed now"));
  }
}

const iconButton = (action, value, name, icon, more) => button(action, value, ICONS[icon], { look: "icon-button", name, tip: name, more });
/** A coloured dot with no shape of its own. A state is shown with statusMark (access.js) instead, which has one. */
const dot = (colour = "") => `<span class="dot ${colour}"></span>`;

/* ---------- The corner panels as the room allows ---------- */

/** A corner panel's width, and the least the court keeps between open panels. */
const PANEL = 304;
const COURT_ROOM = 456;
/** Narrower than this, or shorter, the Kept folders row joins the Orders panel's heading. */
const ONE_ROW = { width: 1180, height: 660 };
/** Which corner panels are open as drawn. Each the King opened stays open while the window has room for it
    beside the court; without room it folds to its heading, the one opened longer ago first, and it opens
    again by itself when the room comes back. What the King chose is kept: `ui.showsActivity`, `ui.showsOrders`. */
function panelsOpen() {
  const width = $("#app").clientWidth;
  let [activity, orders] = [ui.showsActivity, ui.showsOrders];
  if (activity && orders && width < PANEL * 2 + COURT_ROOM) {
    if (ui.lastPanel === "orders") activity = false;
    else orders = false;
  }
  if (width < PANEL + COURT_ROOM) activity = orders = false;
  return { activity, orders };
}
/** Whether the Kept folders row is in the Orders panel's heading, not a row of its own over it. */
const isOneRow = () => $("#app").clientWidth < ONE_ROW.width || $("#app").clientHeight <= ONE_ROW.height;

/* ---------- The bar ---------- */

function drawBar() {
  const isBusy = runningRecords().length > 0;
  const mark = '<span class="name" lang="hi">मंत्री</span>';
  const path = court.workspacePath;
  const reason = "The working folder cannot change while an order is running.";
  put(
    "#bar-left",
    showsCourt()
      ? button("chooseFolder", "", `${mark}<i></i><span class="clip">${path ? escape(lastFolder(path)) : "no folder chosen"}</span>`, {
          look: "folder",
          name: `Working folder: ${path || "none chosen"}. ${isBusy ? reason : "Change"}`,
          tip: isBusy ? reason : path || "Choose a working folder",
          more: isBusy ? 'aria-disabled="true"' : "",
        })
      : `<span class="folder">${mark}</span>`,
  );
  put(
    "#bar-right",
    stillBadge() +
      (showsCourt() ? viewSwitch() : "") +
      iconButton("findCommand", "", withKeys("Find a command", "commandSearch"), "search") +
      (hasFeature("findPastWork") ? iconButton("findPastWork", "", withKeys("Find past work", "findPastWork"), "findPast") : "") +
      iconButton("hold", "", withKeys(ui.isHeld ? "Let the court move" : "Hold the court still", "hold"), ui.isHeld ? "play" : "pause") +
      iconButton("toggleTerminal", "", withKeys(`${pane.isOpen ? "Hide" : "Open"} Your Terminal`, "terminal"), "terminal") +
      iconButton("openPage", "general", "Settings", "settings"),
  );
  $("#bar-left").hidden = $("#bar-right").hidden = !!ui.page;
  $("#bar").inert = !!(ui.dialog || ui.page);
}

/** The switch between the three ways the court is shown: the list, the card in front, and its chronicle (thread.js).
    The card and the chronicle need an order to show; with none on record they cannot be chosen. */
function viewSwitch() {
  const now = currentView();
  const hasOrder = !!viewOrder();
  const parts = shownViews().map((v) => {
    const isOff = v.id !== "list" && !hasOrder;
    return button("showView", v.id, v.word, {
      look: "view-part",
      name: `${v.name} (${v.keys})${isOff ? ". No order to show yet" : ""}`,
      tip: `${v.name} (${v.keys})`,
      more: `aria-pressed="${now === v.id}"${isOff ? ' aria-disabled="true"' : ""}`,
    });
  });
  return `<div class="view-switch" role="group" aria-label="Show the court as">${parts.join("")}</div>`;
}

/* ---------- The court ---------- */

const ATTENDANTS = ["acharya", "sarathi", "senapati", "doot"];
let cast = [];

/** Who is in the scene: a body for each task in hand, or one for a member at rest.
    When the last order ends, its tasks stay in place until the King has read of it.
    A step of a plan that waits to start is there too, with the tasks it waits for, so a line can join them. */
function present() {
  const atWork = runningRecords().filter((r) => !isWaiting(r));
  const lastEnded = atWork.length ? null : recordOf(ui.lastEnded);
  const records = lastEnded ? [lastEnded] : atWork;
  const awaited = new Set(records.flatMap((r) => r.delegations.flatMap((t) => openWaits(t).map((w) => w.id))));
  return ATTENDANTS.flatMap((persona) => {
    const tasks = records.flatMap((record) => record.delegations.filter((t) => t.persona === persona).map((task) => ({ record, task })));
    const isLive = ({ task }) => task.status === "running" || task.status === "waiting";
    const live = tasks.filter(isLive);
    const ended = tasks.filter((x) => !isLive(x)).at(-1);
    // Ended tasks a waiting step still waits for: held for the King's merge, or dropped.
    const held = tasks.filter((x) => !isLive(x) && awaited.has(x.task.id) && x !== ended);
    const keepsEnded = ended && (ended.task.status === "failed" || awaited.has(ended.task.id));
    const shown = live.length ? [...held, ...live, ...(keepsEnded ? [ended] : [])] : ended ? [...held, ended] : held;
    if (!shown.length) return [memberAtRest(persona)];
    return shown.map(({ record, task }) => {
      const isQuiet = !!stallOf(task.id);
      const asking = task.status === "running" && questionOf(task.id);
      const isStuck = droppedWaits(task).length > 0;
      const state = taskState(task);
      return {
        id: task.id,
        persona,
        record,
        task,
        state: isQuiet ? "flag" : asking || isStuck ? "ask" : state.look,
        word: isQuiet ? "Gone quiet" : asking ? "Awaits your word" : isStuck ? "Needs your choice" : state.word,
        since: task.status === "running" ? toDate(task.startedAt) : null,
        about: task.summary,
      };
    });
  });
}

/** The lines on the court: from each step that waits to start to each task on the court it waits for. */
const waitLines = (shown) =>
  shown.flatMap((x) =>
    x.task ? openWaits(x.task).filter((w) => shown.some((y) => y.id === w.id)).map((w) => ({ from: x.id, to: w.id, isDropped: w.standing === "dropped" })) : [],
  );

/** Pointing at either end of a line names both: what a waiting step waits for, and what waits for a task. */
function lineWords(x, lines) {
  const name = (id) => {
    const task = taskOf(id);
    return task ? `${taskKey(task)} (${task.summary})` : "a task";
  };
  const waits = lines.filter((l) => l.from === x.id).map((l) => name(l.to));
  const waitedOn = lines.filter((l) => l.to === x.id).map((l) => name(l.from));
  const list = (names) => (names.length > 1 ? `${names.slice(0, -1).join(", ")} and ${names.at(-1)}` : names[0]);
  const words = [];
  if (waits.length) words.push(`${name(x.id)} waits for ${list(waits)}`);
  if (waitedOn.length) words.push(`${list(waitedOn)} ${waitedOn.length === 1 ? "waits" : "wait"} for ${name(x.id)}`);
  return words.join(". ");
}

/** A member with no task of its own: at rest, or a service at its own work. */
function memberAtRest(persona) {
  const { status, detail, since } = personaState(persona);
  if (status === "idle") return { id: persona, persona, state: "idle", word: "", since: null, about: "" };
  const isWatching = persona === "sarathi";
  const look = status === "flagged" ? "flag" : isWatching || status === "waiting" ? "wait" : "work";
  const word =
    status === "flagged" ? "Flagged a task" : status === "waiting" ? "Waiting" : isWatching ? "Watching" : persona === "doot" ? "Carrying" : "Working";
  return { id: persona, persona, state: look, word, since: toDate(since), about: detail.replace(/^Watching: /, "") };
}

function centreState() {
  if (!court.workspacePath || !showsCourt()) return "off";
  if (court.stalls.some((s) => s.persona === "mantri")) return "flag";
  return { working: "work", waiting: "wait", flagged: "flag" }[personaState("mantri").status] || "idle";
}

function drawCourt() {
  const before = cast;
  cast = present();
  // A body goes from rest to the task it is handed, and back, without leaving the path.
  for (const x of cast) {
    if (x.task && !Scene.find(x.id) && !cast.some((y) => y.id === x.persona)) Scene.rename(x.persona, x.id);
    if (!x.task && !Scene.find(x.id)) Scene.rename(before.find((y) => y.persona === x.persona)?.id, x.id);
  }

  const { status, detail } = personaState("mantri");
  const isOpen = (id) => `aria-expanded="${ui.member?.id === id}"`;
  const centre = button("showDetails", "mantri", "", {
    look: "body centre",
    name: `MANTRI, ${member("mantri").title}. ${status === "idle" ? "Idle" : detail}. Show details`,
    more: isOpen("mantri"),
  });
  const lines = waitLines(cast);
  const bodies = cast.map((x) => {
    const joined = lineWords(x, lines);
    return button(
      "showDetails",
      x.id,
      // Under the name, what the King chose to see there (motion.js).
      `<span class="who">${escape(nameOf(x.persona))}</span>${underFigure(x)}`,
      {
        look: `body is-${x.state}`,
        name: `${nameOf(x.persona)}, ${member(x.persona).title}. ${x.word || "Idle"}${x.about ? ": " + x.about : ""}.${joined ? ` ${joined}.` : ""} Show details`,
        tip: joined || undefined,
        more: `${isOpen(x.id)} data-body="${escape(x.id)}"`,
      },
    );
  });
  const isRedrawn = putEach("#bodies", [centre, ...bodies]);

  const isCovered = !!(ui.card || ui.page || !showsCourt());
  $("#court").classList.toggle("covered", isCovered);
  $("#court").inert = !!(ui.page || ui.dialog || !showsCourt());
  for (const id of ["#bodies", "#talk", "#notices"]) $(id).inert = !!ui.card;
  Scene.cover(isCovered);
  if (isCovered) Caption.clear();
  Scene.set(centreState(), cast.map(({ id, persona, state }) => ({ id, persona, state })), lines);
  if (isRedrawn) Scene.placeLabels();
  placeOverlay();
}

/** One member's details: what it is doing, and the way to it. */
function drawDetails() {
  const el = $("#details");
  const id = ui.member?.id;
  const x = id === "mantri" ? { id, persona: id, state: centreState() } : cast.find((c) => c.id === id);
  if (!x || ui.card || ui.page || !showsCourt()) {
    ui.member = null;
    el.hidden = true;
    put(el, "");
    Scene.hold(false);
    return;
  }
  const { persona, task } = x;
  const record = x.record || (persona === "mantri" ? runningRecords().find((r) => !isWaiting(r)) : null);
  const state = personaState(persona);
  const word = x.word || { idle: "Idle", working: "Working", waiting: "Waiting", flagged: "Flagged" }[state.status];
  const colour = LOOK_COLOURS[x.state] || "mute";
  const mark = lookMark(x.state, colour);
  const row = (name, html, isStrong) => (html ? `<dt>${name}</dt><dd class="${isStrong ? "strong" : ""}">${html}</dd>` : "");
  const now = !task
    ? escape(state.detail || "Nothing in hand")
    : task.status === "running"
      ? `<span class="mono">${escapeCommand(state.detail)}</span>`
      : task.status === "completed"
        ? "Handed back to MANTRI"
        : task.status === "waiting"
          ? escape(partWaitWords(task))
          : escape(task.outcome || "Nothing was handed back");
  const tool =
    member(persona).kind === "service"
      ? ""
      : escape(toolName(toolIDOf(persona))) + (court.backendChoice.overrides[persona] ? "" : ' <span class="mute">· court default</span>');
  const actions = !record
    ? ""
    : button("openWork", `${record.order.id}|${task?.id || ""}`, task ? "Open its work" : "Open the order", { look: "button small" }) +
      (task?.status === "running" && record.order.status === "running" ? stopTaskButton(task) : "") +
      (task?.status === "waiting" ? taskActionButtons(record, task) : "");
  put(
    el,
    `<div class="stem"></div>
    <h3 id="details-title">${task ? `<span class="mono">${escape(taskKey(task))}</span>` : `<b>${escape(nameOf(persona))}</b>`}${mark}<span>${word} ${running(x.since)}</span></h3>
    <dl>${task ? row("Task", escape(task.summary), true) : row("Role", escape(member(persona).title), true)}${record ? row("Order", escape(record.order.text)) : ""}${row("Now", now)}</dl>
    ${tool ? `<hr><dl>${row("Tool", tool)}</dl>` : ""}
    ${actions ? `<div class="actions">${actions}</div>` : ""}`,
  );
  el.hidden = false;
  Scene.hold(true);
  placeOverlay();
}
const stopTaskButton = (task) =>
  button("stopTask", task.id, "Stop task", { look: "button small bad", name: `Stop task: ${nameOf(task.persona)}, ${task.summary}` });

/** Keeps the centre's button on the centre, and the details beside their member with a line between them. */
function placeOverlay() {
  const { x, y, r } = Scene.shape;
  const centre = $(".centre");
  if (centre) {
    const size = r * 1.9;
    centre.style.cssText = `opacity:1;width:${size}px;height:${size}px;left:${-size / 2}px;top:${-size / 2}px;transform:translate(${x}px,${y}px)`;
  }
  placeCaption();
  const el = $("#details");
  if (!ui.member || el.hidden) return;
  const isCentre = ui.member.id === "mantri";
  const at = isCentre ? { x, y } : Scene.find(ui.member.id);
  if (!at) return;
  const TOP = 48;
  const room = Scene.area;
  const gap = isCentre ? r * 0.7 : 36;
  const width = el.offsetWidth;
  const height = el.offsetHeight;
  const bottom = $("#app").clientHeight - 12;
  const clampY = (value) => Math.max(TOP, Math.min(bottom - height, value));
  const stem = el.firstElementChild;
  const isAbove = at.y - gap - 20 - height >= TOP;
  const isRightward = at.x >= x;
  const beside = isRightward ? at.x + gap + 18 : at.x - gap - 18 - width;
  if (!isAbove && beside >= room.x + 8 && beside + width <= room.x + room.w - 8) {
    const top = clampY(at.y - 60);
    el.style.transform = `translate(${beside}px,${top}px)`;
    stem.hidden = false;
    stem.style.cssText = `top:${at.y - top}px;width:17px;height:1px;${isRightward ? "right" : "left"}:100%`;
    return;
  }
  const left = Math.max(room.x + 10, Math.min(room.x + room.w - width - 10, at.x - width / 2));
  const top = clampY(isAbove ? at.y - gap - 18 - height : at.y + gap + (isCentre ? 18 : 44));
  el.style.transform = `translate(${left}px,${top}px)`;
  const length = isAbove ? at.y - gap - top - height : top - at.y - gap;
  stem.hidden = length <= 0;
  stem.style.cssText = `width:1px;left:${at.x - left}px;height:${length}px;${isAbove ? "top" : "bottom"}:100%`;
}

/* ---------- The talk: what is asked, what MANTRI says, and the order box ---------- */

const SHOWN_MERGES = 2;
function drawTalk() {
  // While a card or the settings cover the court, what waits on the King comes in front of them, not behind.
  const isCovered = showsCourt() && !!(ui.card || ui.page);
  const waiting = waitingList({ isCovered });
  const ready = [...(waiting ? [waiting] : []), ...ui.unread.map(recordOf).filter(Boolean).map(unreadRow)];
  drawNews(isCovered ? ready : []);
  // Held work waiting on the King comes first, then GitHub actions waiting for a click (an open card
  // shows its own), then word of reports, then the last exchange.
  // Work held on other held work is reviewed from the top of its stack.
  const merges = court.waitingMerges.filter((m) => !mergesOver(m.delegationID).length);
  const rows = merges.slice(0, SHOWN_MERGES).map(mergeRow);
  if (merges.length > SHOWN_MERGES) {
    const next = merges[SHOWN_MERGES];
    rows.push(`<div class="asked">${button("openMerge", next.delegationID, `${merges.length - SHOWN_MERGES} more ready to merge`, { look: "text-button" })}</div>`);
  }
  const notes = ui.deliveryNotes.map(taskOf).filter((t) => t?.delivery);
  rows.push(...notes.slice(-SHOWN_MERGES).map(deliveryRow));
  if (notes.length > SHOWN_MERGES) {
    const first = notes[0];
    rows.push(`<div class="asked">${button("openDelivery", first.id, `${notes.length - SHOWN_MERGES} more merged on their own`, { look: "text-button" })}</div>`);
  }
  rows.push(...ui.kingsSteps.map(taskOf).filter((t) => t?.delivery).map(kingsStepsRow));
  rows.push(...runningRecords().flatMap((r) => r.delegations.filter((t) => droppedWaits(t).length).map((t) => droppedWaitRow(t))));
  rows.push(...askRows());
  rows.push(...rulesAskRows());
  if (!isCovered) rows.push(...ready);
  rows.push(...folderOfferRows());
  // The last exchange, chat-style: see exchange.js.
  const exchange = exchangeRows();
  rows.push(...exchange.rows);
  rows.push(echoRow(exchange.rounds));
  rows.push(mantriRow());
  const lines = $("#lines");
  const wasAtBottom = lines.scrollTop + lines.clientHeight >= lines.scrollHeight - 24;
  const top = lines.scrollTop;
  const isNew = put(lines, rows.join(""));
  markUnanswerable(lines);
  drawOrderBox();
  // Newest at the bottom: when the lines change, the last of them comes into sight.
  if (isNew) lines.scrollTop = wasAtBottom ? lines.scrollHeight : top;
}

/** The reports that are ready, over the card or the settings, where the order box would be. The card makes room for them. */
function drawNews(rows) {
  const el = $("#news");
  put(el, rows.join(""));
  el.hidden = !rows.length;
  el.inert = !!ui.dialog;
  $("#app").classList.toggle("has-news", rows.length > 0);
  $("#app").style.setProperty("--news", rows.length ? `${el.offsetHeight + 10}px` : "0px");
}

function unreadRow({ order }) {
  const hasFailed = order.status === "failed";
  const text = escape(order.text);
  return `<div class="says ${hasFailed ? "red" : ""}">${emblem("mantri")}<p class="clip">${hasFailed ? "An order failed" : "The report is ready"}: ${text}</p><span class="spacer"></span>${button(
    "openCard",
    order.id,
    "Read",
    { look: "button small main", name: `Read about: ${order.text}` },
  )}${hasFailed ? button("giveAgain", order.id, "Give again", { look: "button small", name: `Give the order again: ${order.text}` }) : ""}${iconButton("setAside", order.id, "Clear this; it stays in Orders", "remove")}</div>`;
}

/** Work held on its branch, waiting for the King to merge or discard it. */
function mergeRow(merge) {
  const words = merge.problem ? "Could not be merged" : merge.review?.state === "underway" ? `${escape(nameOf(merge.review.reviewer))} is reviewing` : "Ready to merge";
  return `<div class="says ${merge.problem ? "red" : ""}">${emblem(merge.persona)}<p class="clip">${words}: ${escape(merge.summary)}</p><span class="spacer"></span>${button(
    "openMerge",
    merge.delegationID,
    "Review",
    { look: "button small main", name: `Review the work to merge: ${merge.summary}` },
  )}</div>`;
}

/** Work the court merged on its own, in a folder that does not ask: its note waits to be read. */
function deliveryRow(task) {
  return `<div class="says">${emblem(task.persona)}<p class="clip">Merged on its own: ${escape(task.summary)}</p><span class="spacer"></span>${button(
    "openDelivery",
    task.id,
    "Read",
    { look: "button small main", name: `Read what was merged: ${task.summary}` },
  )}${iconButton("dropDeliveryNote", task.id, "Clear this; it stays on its task", "remove")}</div>`;
}

/** Merged work whose plan left steps only the King can do: the row waits until the King marks them done. */
function kingsStepsRow(task) {
  const count = kingsStepsOf(task).length;
  return `<div class="says yours">${emblem(task.persona)}<p class="clip">Merged, ${count === 1 ? "one step is" : `${count} steps are`} yours to do: ${escape(task.summary)}</p><span class="spacer"></span>${button(
    "openDelivery",
    task.id,
    "See them",
    { look: "button small main", name: `See the steps left for you: ${task.summary}` },
  )}${iconButton("doneKingsSteps", task.id, "Mark them done; they stay listed on the task", "remove")}</div>`;
}

/** A step of a plan that waits for a task that will never be merged: it starts only if the King says so. */
function droppedWaitRow(task) {
  const named = `${taskKey(task)}, ${task.summary}`;
  const gone = droppedWaits(task);
  const words = `waits for ${waitNames(gone)}, which ${gone.length === 1 ? "was" : "were"} not merged`;
  return `<div class="says warm choice">${emblem(task.persona)}<p class="clip"><b class="mono">${escape(taskKey(task))}</b> ${escape(words)}: ${escape(task.summary)}</p><span class="spacer"></span>${button(
    "startWaitingTask",
    task.id,
    "Start anyway",
    { look: "button small main", name: `Start anyway, from the folder as it is: ${named}` },
  )}${button("stopTask", task.id, "Drop it too", { look: "button small bad", name: `Drop it too: ${named}` })}</div>`;
}

/** The steps of a task's approved plan that only the King can do, each with its number in the plan. Its last approved plan counts.
    A plan given out a task to a step leaves them to the King once the last of its steps is merged. */
function kingsStepsOf(task) {
  // A plan given out leaves its King's steps to its last step, not to the task that proposed it.
  if ((recordOf(task.orderID)?.delegations || []).some((t) => t.partOf === task.id)) return [];
  if (task.partOf) {
    const steps = (recordOf(task.orderID)?.delegations || []).filter((t) => t.partOf === task.partOf && t.id !== task.id);
    if (!steps.every((t) => t.status === "completed" && t.delivery?.way !== "kept" && !mergeOf(t.id))) return [];
  }
  const owner = task.partOf || task.id;
  const plans = (recordOf(task.orderID)?.questions || []).filter(
    (q) => q.delegationID === owner && q.kind === "plan" && q.status === "answered" && q.answer?.verdict === "approve",
  );
  const plan = plans.sort((a, b) => a.askedAt - b.askedAt).pop();
  return plan ? plan.steps.map((s, i) => ({ ...s, number: i + 1 })).filter((s) => s.byKing) : [];
}

/** The steps left for the King, as a part of a card. */
function kingsStepsPart(task, heading) {
  const steps = kingsStepsOf(task);
  if (!steps.length) return "";
  const items = steps.map((s) => `<li><span class="num">${s.number}</span><div><b>${escape(s.title)}</b>${s.detail ? `<p class="note">${escape(s.detail)}</p>` : ""}</div></li>`).join("");
  return `<section class="merge-part kings-steps"><h3 class="label">${heading}</h3><ol>${items}</ol><p class="note">Only you can do ${steps.length === 1 ? "it" : "these"}: ${escape(nameOf(task.persona))} left ${steps.length === 1 ? "it" : "them"} for you, as its approved plan said. The number is the step's place in the plan.</p></section>`;
}

/** The one line above the order box: what the King should know before giving the next order.
    MANTRI's word on each order is beside the order (see exchange.js). */
function mantriRow() {
  if (!court.workspacePath) {
    return `<div class="says first">${emblem("mantri")}<p>Choose a working folder to begin.</p>${button("chooseFolder", "", "Choose Folder…", { look: "button main" })}</div>`;
  }
  if (court.stalls.length) {
    const isMantri = court.stalls.length === 1 && court.stalls[0].persona === "mantri";
    const choice = isMantri ? "stop the order" : court.stalls.length > 1 ? "stop them" : "stop the task";
    const look = button("openWaiting", stallKey(court.stalls[0]), "What is stuck", { look: "button small", name: "Show what is stuck, and what you can do" });
    return `<div class="says wraps red">${ICONS.warning}<p>${escape(stallWords(court.stalls))} You can wait, or ${choice}.</p>${look}</div>`;
  }
  const blocker = orderBlocker();
  const waits = ui.waitsToGo ? ` ${WAITING_WORDS}` : "";
  if (blocker) return `<div class="says wraps warm">${ICONS.clock}<p id="blocker">${escape(blocker)}${waits}</p></div>`;
  // With nothing under way, MANTRI greets the King with starters (states.js).
  return runningRecords().length ? "" : greeting();
}

/** The words the order box was last sized for. */
let sizedFor = null;

function drawOrderBox() {
  const box = $("#order-box");
  const text = $("#order-text");
  const give = $("#give");
  // While the court starts, an order can still be given: it goes once the court is ready.
  const isBlocked = !!orderBlocker() && !isStarting();
  if (text.value !== ui.draft) text.value = ui.draft;
  keepDraft(ORDER_BOX, ui.draft);
  box.classList.toggle("has-text", !!ui.draft);
  box.classList.toggle("blocked", isBlocked);
  // Measured as one line first, so the box can shrink again.
  box.classList.remove("long");
  text.style.height = "38px";
  box.classList.toggle("long", text.scrollHeight > 44);
  text.style.height = `${Math.min(158, Math.max(38, text.scrollHeight))}px`;
  // Only when the words change: a box scrolled by hand is left where it is as the court is drawn again.
  if (sizedFor !== text.value) keepCaretInSight(text);
  sizedFor = text.value;
  if (!give.firstChild) give.innerHTML = ICONS.give;
  // The hint and the button's name follow the key chosen to give an order (keys.js);
  // a narrow box keeps only the key that gives it (the roomy part, window.css).
  const { keys, name, newLine } = SEND_KEYS[sendKey];
  const hint = `<kbd>${keys}</kbd> give<span class="roomy"> · <kbd>${newLine[0]}</kbd> new line</span>`;
  if (box.querySelector(".keys").innerHTML !== hint) box.querySelector(".keys").innerHTML = hint;
  give.ariaLabel = `Give Order (${name})`;
  give.dataset.tip = `Give Order (${name})`;
  give.disabled = isBlocked || !ui.draft.trim();
  give.tabIndex = ui.draft ? 0 : -1;
  fit();
}

/** Scrolls a box grown as tall as it may be so the caret's line is in sight: words put in it whole, as the last
    order brought back with ↑, or the box measured again as it grows, would otherwise leave the caret out of it. */
function keepCaretInSight(text) {
  if (text.scrollHeight <= text.clientHeight) return;
  const style = getComputedStyle(text);
  // A copy of the box's words up to the caret, laid out as the box lays them out, says where the caret's line is.
  const copy = document.createElement("div");
  for (const part of ["font", "lineHeight", "letterSpacing", "wordSpacing", "paddingTop", "paddingBottom", "tabSize"]) copy.style[part] = style[part];
  Object.assign(copy.style, { position: "absolute", visibility: "hidden", left: "-10000px", top: "0", boxSizing: "border-box", width: `${text.clientWidth}px`, whiteSpace: "pre-wrap", overflowWrap: "break-word" });
  copy.textContent = text.value.slice(0, text.selectionEnd);
  const caret = document.createElement("span");
  caret.textContent = "\u200b";
  copy.append(caret);
  document.body.append(copy);
  const line = parseFloat(style.lineHeight) || 24;
  const [above, below] = [parseFloat(style.paddingTop) || 0, parseFloat(style.paddingBottom) || 0];
  // The top of the caret's line: the mark itself sits a little below it, inside the line.
  const top = above + Math.floor((caret.offsetTop - above) / line) * line;
  copy.remove();
  if (top < text.scrollTop + above) text.scrollTop = top - above;
  else if (top + line > text.scrollTop + text.clientHeight - below) text.scrollTop = top + line + below - text.clientHeight;
}

/** The room across the window between the corner panels. */
function roomAcross() {
  const open = panelsOpen();
  const left = open.activity ? PANEL : 0;
  return { x: left, w: $("#app").clientWidth - left - (open.orders ? PANEL : 0) };
}
/** The Allowance panel's box in the window (allowance.js), or null when it is not drawn. */
function allowanceBox() {
  const el = $("#allowance");
  if (el.hidden) return null;
  const [box, app] = [el.getBoundingClientRect(), $("#app").getBoundingClientRect()];
  return { left: box.left - app.left, bottom: box.bottom - app.top };
}
/** The room beside the Allowance panel: as much is kept clear at the left as the panel takes at the right, so the
    court stays in the middle of the window, over the talk. */
function besideAllowance(room, panel) {
  const cut = Math.max(0, room.x + room.w - (panel.left - 8));
  return { ...room, x: room.x + cut, w: room.w - 2 * cut };
}
/** Whether the court keeps the least room it needs beside the Allowance panel. */
function hasRoomBesideAllowance() {
  const panel = allowanceBox();
  return !panel || besideAllowance(roomAcross(), panel).w >= COURT_ROOM;
}

/** Tells the scene how much room it has between the panels, the bar and the order box. The court keeps clear of the
    Allowance panel: beside it while that leaves the court its least room, and below it when not. */
function fit() {
  const app = $("#app");
  let room = { ...roomAcross(), y: 40 + (court.notices.length ? $("#notices").offsetHeight + 8 : 0) };
  app.style.setProperty("--left", `${room.x}px`);
  app.style.setProperty("--right", `${app.clientWidth - room.x - room.w}px`);
  const panel = allowanceBox();
  if (panel && panel.bottom + 6 > room.y) {
    const beside = besideAllowance(room, panel);
    room = beside.w >= COURT_ROOM ? beside : { ...room, y: panel.bottom + 6 };
  }
  // The talk keeps out of the court's smallest strip, so the figures and every line in it stay in sight.
  app.style.setProperty("--talk-top", `${room.y + 120 + 6}px`);
  const height = Math.max(120, $("#talk").offsetTop - room.y - 6);
  Scene.size(app.clientWidth, app.clientHeight, { ...room, h: height });
}

function drawNotices() {
  const rows = court.notices.map(
    ({ text }, i) =>
      `<div class="notice">${ICONS.warning}<p>${escape(text)}</p>${button("dismiss", i, "Dismiss", { look: "text-button", name: `Dismiss: ${text.slice(0, 60)}` })}</div>`,
  );
  if (rows.length > 1) rows.push(button("dismissAll", "", "Dismiss all", { look: "text-button" }));
  put("#notices", rows.join(""));
}

/* ---------- The corner panels ---------- */

/** The order the activity belongs to: the one whose card is open, or the newest at work, or the newest of all. */
function orderOnShow() {
  return recordOf(ui.card) || runningRecords().findLast((r) => !isWaiting(r)) || court.records.at(-1) || null;
}

const RECENT_ORDERS = 30;

function drawPanels() {
  const isHidden = !showsCourt() || !!ui.page;
  const open = panelsOpen();
  for (const [id, isOpen] of [["#activity", open.activity], ["#orders", open.orders]]) {
    $(id).hidden = isHidden;
    $(id).classList.toggle("open", isOpen);
  }
  if (isHidden) return;
  const record = orderOnShow();
  const lines = record ? shownActivity(record) : [];
  if (open.activity) drawActivity(record, lines);
  else drawLatestActivity(lines.at(-1));
  drawOrders();
}

function drawLatestActivity(latest) {
  const words = latest && `${escape(nameOf(latest.persona))} · ${escape(plainText(latest.text.slice(0, 200)))}`;
  const at = latest && escape(exactTime(toDate(latest.at)));
  const isLive = !!latest && runningRecords().length > 0;
  put(
    "#activity",
    `<button class="panel-head" data-action="toggleActivity" data-key="toggleActivity:" aria-expanded="false"${at ? ` data-tip="Latest line at ${at}"` : ""}>${statusMark(isLive ? "dot" : "dash", isLive ? "warm" : "mute")}${words ? '<span class="spoken">Activity. Latest: </span>' : ""}<span class="clip">${words || "Activity"}</span><span class="spacer"></span>${latest ? `<time>${clock(toDate(latest.at))}</time><span class="spoken">, latest line at ${at}</span>` : ""}${ICONS.up}</button>`,
  );
}

/** The activity grows line by line, and an order can have thousands: what is there is left alone and new lines are added.
    A run of edits by one member is one entry (see `foldEdits`), so the newest entry may grow: it alone is drawn again. */
function drawActivity(record, lines) {
  const title = record ? escape(record.order.text) : "";
  put(
    "#activity",
    `<div class="panel"><button class="panel-head" data-action="toggleActivity" data-key="toggleActivity:" aria-expanded="true"><span class="caps" id="activity-title">Activity</span><span class="mono clip">${title}</span><span class="spacer"></span>${ICONS.down}</button><div class="scroll" data-scroll="activity" data-key="activity" id="log" tabindex="0" role="log" aria-labelledby="activity-title" aria-describedby="log-keys" data-roves="time.when"></div><p id="log-keys" class="spoken">The arrow keys go from one line's time to the next.</p></div>`,
  );
  const log = $("#log");
  const isLoading = !!record && court.loadedOrderID !== record.order.id;
  const entries = foldEdits(lines);
  const keys = entries.map(entryKey);
  const drawn = log.drawnKeys || [];
  const last = drawn.length - 1;
  const isContinued =
    drawn.length > 0 &&
    log.orderID === record?.order.id &&
    keys.length >= drawn.length &&
    drawn.every((key, i) => key === keys[i] || (i === last && firstOfKey(key) === firstOfKey(keys[i])));
  const isAtBottom = log.scrollTop + log.clientHeight >= log.scrollHeight - 24;
  if (isContinued) {
    // The newest entry was a run of edits that has grown, or an edit that a second one made a run.
    if (drawn[last] !== keys[last]) growEntry(log.lastElementChild, entries[last], drawn[last]);
    log.insertAdjacentHTML("beforeend", entries.slice(drawn.length).map(activityEntry).join(""));
  } else {
    const nothing = isLoading ? "Fetching what happened…" : "Nothing has happened yet.";
    log.innerHTML = entries.map(activityEntry).join("") || `<p class="none">${nothing}</p>`;
  }
  log.drawnKeys = keys;
  log.orderID = record?.order.id;
  // A running order is followed, unless the King has scrolled up to read.
  const isRunning = record?.order.status === "running";
  const isGrown = keys.length !== drawn.length || keys.at(-1) !== drawn.at(-1);
  if (isRunning && (isAtBottom || !isContinued) && isGrown) log.scrollTop = log.scrollHeight;
  if (!isRunning && !isContinued) log.scrollTop = 0;
}

/* ---------- Edits in a row, and merges ---------- */

/** The tools that change a file, by every name the court's tools give them: a line of such a tool is an edit. */
const EDIT_TOOLS = new Set(["Edit", "MultiEdit", "Write", "NotebookEdit", "apply_patch", "edit", "create"]);
/** A tool's line says the tool, then what it worked on: "Edit: Sources/a.swift". */
const toolOfLine = (line) => line.text.split(":", 1)[0].trim();
const isEditLine = (line) => line.kind === "tool" && EDIT_TOOLS.has(toolOfLine(line));
/** What an edit worked on: the files it names, without the tool's name. */
const editedPaths = (line) => line.text.slice(line.text.indexOf(":") + 1).split(",").map((p) => p.trim()).filter(Boolean);

/** Lines as they are listed: each on its own, except edits one member made one after another, which are one entry
    `{edits: [line, …]}`. A single edit stays a line of its own. */
function foldEdits(lines) {
  const entries = [];
  for (const line of lines) {
    const before = entries.at(-1);
    const run = before?.edits || (before && isEditLine(before) ? [before] : null);
    if (run && isEditLine(line) && run[0].persona === line.persona && run[0].delegationID === line.delegationID) {
      entries[entries.length - 1] = { edits: [...run, line] };
    } else entries.push(line);
  }
  return entries;
}
/** An entry's key: its first line and how many lines it holds, so a run that grows is seen to have changed. */
const entryKey = (entry) => (entry.edits ? `${entry.edits[0].id}#${entry.edits.length}` : `${entry.id}#1`);
const firstOfKey = (key) => key.slice(0, key.lastIndexOf("#"));

/** The files a run of edits changed, in the order first changed, said in a few words. */
function editedFiles(edits) {
  const files = [...new Set(edits.flatMap(editedPaths))];
  const named = files.slice(0, 2).map((f) => f.split("/").at(-1));
  return files.length > 2 ? `${named.join(", ")} and ${files.length - 2} more` : named.join(" and ");
}

/** Whether a line is the court's word on a merge: work merged, kept unmerged, or not merged after all. It is one line. */
const isMergeLine = (line) => line.kind === "note" && /^(The King merged the work|The King chose not to merge|The work could not be merged)/.test(line.text);
/** The first sentence of a merge's line: what became of the work. The rest (commit, branch, folder) opens on request.
    A stop inside brackets, as in a task's summary ("(use e.g. v2. tools)"), does not end it. */
function mergeHeadline(text) {
  let depth = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === "(") depth += 1;
    else if (c === ")") depth = Math.max(0, depth - 1);
    else if ((c === "." || c === ":") && depth === 0 && (i + 1 === text.length || /\s/.test(text[i + 1]))) return text.slice(0, i + 1);
  }
  return text;
}

/** A time on a line, to the second, whose exact day and time a pointer resting on it finds, or the keyboard's focus.
    The clock is drawn by its style from `data-clock`, so the line's words stay its words; its name is the exact time.
    In a long list (`isInList`), the arrow keys reach it rather than Tab (access.js, `data-roves`). */
function timeTag(date, isInList = false) {
  const exact = escape(exactTime(date));
  return `<time class="when" datetime="${date.toISOString()}" data-clock="${escape(clockWithSeconds(date))}" tabindex="${isInList ? -1 : 0}" role="note" aria-label="${exact}" data-tip="${exact}"></time>`;
}
/** Sets a time drawn by `timeTag` to another moment, where it stands, so the focus on it stays. */
function setTime(el, date) {
  const exact = exactTime(date);
  Object.assign(el.dataset, { clock: clockWithSeconds(date), tip: exact });
  el.setAttribute("datetime", date.toISOString());
  el.setAttribute("aria-label", exact);
}

/** One edit of a run, with its time. */
const editItem = (line, isInList) => `<li><span class="mono">${escapeCommand(line.text)}</span>${timeTag(toDate(line.at), isInList)}</li>`;
/** What a folded run says: how many edits, and to which files. */
const runSummary = (edits) => `<span class="count mono">${plural(edits.length, "edit")}</span> <span class="mono">${escape(editedFiles(edits))}</span>`;

/** One entry of the Activity panel: a line, or a run of edits as one line that opens to show each. */
function activityEntry(entry) {
  if (!entry.edits) return activityLine(entry);
  const { edits } = entry;
  const first = edits[0];
  const key = `edits:${first.id}`;
  const each = edits.map((line) => editItem(line, true)).join("");
  return `<div class="line is-tool is-edits"><div class="from"><span>${escape(nameOf(first.persona))}</span>${timeTag(toDate(edits.at(-1).at), true)}</div><details data-opens="${escape(key)}" ${ui.opened[key] ? "open" : ""}><summary data-key="${escape(key)}">${runSummary(edits)}</summary><ol class="edit-run">${each}</ol></details></div>`;
}

/** The newest entry of the panel has grown: a run of edits takes its new edits where it stands, so the
    focus stays where it is and a screen reader is not read the whole run again; an edit that has become
    a run is drawn again, with the focus put back on the same part of it. */
function growEntry(el, entry, drawnKey) {
  const drawnCount = Number(drawnKey.slice(drawnKey.lastIndexOf("#") + 1));
  if (el.classList.contains("is-edits")) {
    el.querySelector("summary").innerHTML = runSummary(entry.edits);
    setTime(el.querySelector(".from time"), toDate(entry.edits.at(-1).at));
    el.querySelector(".edit-run").insertAdjacentHTML("beforeend", entry.edits.slice(drawnCount).map((line) => editItem(line, true)).join(""));
    return;
  }
  const parts = (within) => [...within.querySelectorAll("time, summary, button")];
  const focused = parts(el).indexOf(document.activeElement);
  const shaper = document.createElement("template");
  shaper.innerHTML = activityEntry(entry);
  const made = shaper.content.firstElementChild;
  el.replaceWith(made);
  if (focused >= 0) refocus(parts(made)[focused]);
}

/** About as many characters as fit in one line of the panel. */
const LINE_WIDTH = 44;

/** One line of activity. A long one is cut short, and always has a way to open it. A merge is one line. */
function activityLine(line) {
  const isMerge = isMergeLine(line);
  const limit = isMerge ? 1 : line.kind === "said" ? 4 : 2;
  const isLong = line.text.length > limit * LINE_WIDTH || line.text.split("\n").length > limit;
  const isOpen = !!ui.opened[line.id];
  const words = line.kind === "tool" ? escapeCommand(line.text) : inline(line.text);
  // What the King told a task from its card is the King's, said to that member.
  const who = line.kind === "told" || line.kind === "answered" ? `You to ${nameOf(line.persona)}` : nameOf(line.persona);
  const toggle = isLong ? button("toggleLine", line.id, isOpen ? "Show less" : "Show all", { look: "text-button", name: lineToggleName(isOpen, who, line.text) }) : "";
  const tag = line.kind === "refused" ? '<span class="red">refused or failed</span>' : isMerge ? '<span class="cyan">merge</span>' : "";
  return `<div class="line is-${line.kind}${isMerge ? " is-merge" : ""}"><div class="from"><span>${escape(who)}</span>${tag}${timeTag(toDate(line.at), true)}</div><p class="${isLong && !isOpen ? `cut-${limit}` : ""}">${words}</p>${toggle}</div>`;
}
const lineToggleName = (isOpen, who, text) => `${isOpen ? "Show less" : "Show all"} of ${who}'s line: ${plainText(text).slice(0, 80)}`;

function orderRow(record) {
  const { order } = record;
  const state = orderState(record);
  const created = toDate(order.createdAt);
  const isAtWork = order.status === "running" && !isWaiting(record);
  const end = isAtWork ? running(created) : order.status === "reported" ? (isToday(created) ? clock(created) : dayAndClock(created)) : state.word.toLowerCase();
  const given = `Given ${exactTime(created)}`;
  return button("openCard", order.id, `${orderMark(record)}<span class="clip">${escape(order.text)}</span><span class="spoken">, ${state.word}, </span><span class="mono">${end}</span><span class="spoken">. ${given}</span>`, {
    look: "row",
    tip: `${order.text}\n${given}`,
    more: `aria-current="${ui.card === order.id}"`,
  });
}

/** The orders in their groups (tasks.js), with what holds each one that waits. */
function drawOrders() {
  const kept = court.keptWorktrees.length;
  const isOpen = panelsOpen().orders;
  // With room, the Kept folders are a row of their own; without, they fold into the Orders heading, in one row.
  const keptRow =
    kept && !isOneRow()
      ? button("openPage", "kept", `<span class="caps">Kept folders</span><span class="mono">${kept}</span><span class="spacer"></span>${ICONS.grow}`, { look: "panel-head kept" })
      : "";
  const keptInHead =
    kept && isOneRow()
      ? button("openPage", "kept", `${ICONS.folder}<span class="mono">${kept}</span>`, { look: "kept-in-head", name: `Kept folders: ${kept}`, tip: `Kept folders: ${kept}` })
      : "";
  const groups = groupedOrders();
  const list = ordersListHTML(groups, RECENT_ORDERS);
  const total = court.records.length;
  const rows = list.html || `<p class="none">${total ? "Nothing in the last 7 days." : "No orders yet."}</p>`;
  const more = total > list.shown ? button("openPage", "orders", `All ${total} orders`, { look: "text-button" }) : "";
  put(
    "#orders",
    `${keptRow}<div class="panel"><div class="panel-head"><span class="caps">Orders</span><span class="mono clip">${ordersSummary(groups)}</span><span class="spacer"></span>${keptInHead}${iconButton("openPage", "orders", "All orders", "grow")}${iconButton("openPage", "watch", "The court at work: every member at work, live", "watch")}${iconButton("toggleOrders", "", isOpen ? "Close the orders panel" : "Open the orders panel", isOpen ? "down" : "up", `aria-expanded="${isOpen}"`)}</div>${isOpen ? `<div class="scroll" data-scroll="orders" data-list>${rows}${more}</div>` : ""}</div>`,
  );
  $("#orders").classList.toggle("has-kept", !!keptRow);
}

/* ---------- An order's card: the report, and the court's work under it ---------- */

function drawCard() {
  const room = $("#card-room");
  const merge = mergeOnShow();
  const record = recordOf(ui.card);
  room.classList.toggle("full", ui.isCardFull);
  room.dataset.size = looks.cardSize;
  room.inert = !!(ui.page || ui.dialog);
  room.hidden = !!ui.page;
  if (merge) return drawMergeCard(room, merge);
  const delivered = deliveryOnShow();
  if (delivered) return drawDeliveryCard(room, delivered);
  if (!record) {
    // A card that had the focus hands it back to the button it was opened from.
    const hadFocus = room.contains(document.activeElement);
    ui.card = null;
    // It drops away as it goes (motion.js).
    if (room.orderID) cardLeaves(room);
    // However the card went (closed, the list, its order deleted), the next card opens as a card.
    ui.reads = false;
    put(room, "");
    if (hadFocus) focusAfterCard();
    room.orderID = null;
    return;
  }
  const isNew = room.orderID !== record.order.id;
  // The height of the card this one takes the place of, if any, to ease from once it is drawn.
  const heightBefore = isNew ? room.querySelector(".card")?.offsetHeight || 0 : 0;
  if (isNew) {
    room.drawnHTML = null;
    put(
      room,
      `<article class="card has-thread ${ui.slide ? `slides-${ui.slide}` : "rises"}" role="dialog" aria-labelledby="card-title" aria-describedby="card-asked" tabindex="-1" data-key="card"><header id="card-head"></header>
      <div class="card-main"><div class="scroll" id="card-scroll" data-key="card-scroll" tabindex="0" role="region" aria-label="The report and the court's work"><div id="card-ask"></div><div id="card-asks"></div><div id="card-body"></div><div id="card-tools"></div><div id="card-tasks"></div><div id="card-past"></div></div>${THREAD_PARTS}<div class="scroll" id="card-chronicle" data-key="card-chronicle" tabindex="0" role="region" aria-labelledby="chronicle-title" hidden></div></div>
      <footer id="card-foot"></footer></article>`,
    );
    room.orderID = record.order.id;
  }
  ui.slide = null;
  // A card that comes to the front is marked New afresh: if it was a report not yet read, or has anything new on it (notify.js).
  if (isNew) ui.freshCard = ui.cameUnread === record.order.id ? record.order.id : null;
  ui.cameUnread = null;
  markSeen();
  if (ui.task) ui.opened[ui.task] = true;
  // A task's own work stands in for the report while it is open.
  const task = ui.cardTask && record.delegations.find((t) => t.id === ui.cardTask);
  if (!task) ui.cardTask = null;
  // So does a past card being read again (reading.js).
  const past = !task && pastCardOnShow(record);
  const view = task?.id || past?.id || "";
  const scroll = $("#card-scroll");
  if (scroll.view !== view) scroll.scrollTop = 0;
  scroll.view = view;
  put("#card-head", cardHead(record));
  // What the card asks of the King comes first: a member's question, then a task waiting for
  // a sign-in or gone quiet (waits.js), then MANTRI's own question (cards.js).
  const ask = !task && !past && closingAsk(record);
  put("#card-ask", past ? "" : askingPart(() => askCards(record, task) + waitCards(record, task)
    + (ask ? closingAskBlock(ask, { inCard: true }) : "")));
  fillAskInputs();
  // GitHub actions waiting for the King's click on this order (see github.js).
  put("#card-asks", past ? "" : askingPart(() => cardAsks(record)));
  for (const part of ["#card-ask", "#card-asks"]) markUnanswerable($(part));
  $(".card").classList.toggle("stacked", cardStackParts(record).isStacked);
  // A report too long to lay out, or one that fails to be, is shown as plain text instead (laidOutOrPlain).
  const words = past && !past.id.startsWith("report:") ? "" : shownReport(record)?.text || "";
  put("#card-body", task ? sessionView(record, task) : laidOutOrPlain(() => (past ? pastView(record, past) : cardBody(record)), words));
  put("#card-tools", task || past ? "" : cardTools(record));
  const tasks = task || past ? "" : record.delegations.map((task) => taskRow(record, task)).join("");
  put("#card-tasks", tasks && `<fieldset class="tasks"><legend>The court's work</legend>${tasks}</fieldset>`);
  put("#card-past", task || past ? "" : pastCardsList(record));
  put("#card-foot", cardFoot(record));
  drawThread(record);
  drawChronicle(record);
  if (isNew) cardHeightEases($(".card"), heightBefore);
  afterCard();
  if (isNew) $(".card").focus({ preventScroll: true });
  if (ui.task) {
    const scroll = $("#card-scroll");
    const task = scroll.querySelector(`details[data-opens="${CSS.escape(ui.task)}"]`);
    if (task) scroll.scrollTop += task.getBoundingClientRect().top - scroll.getBoundingClientRect().top - 20;
    ui.task = null;
  }
}

function cardHead(record) {
  const { order } = record;
  const state = orderState(record);
  const created = toDate(order.createdAt);
  const size = ui.isCardFull ? iconButton("resizeCard", "", "Make this smaller", "shrink") : iconButton("resizeCard", "", "Fill the window", "grow");
  const { kind, pager } = cardStackParts(record);
  // When and where, to the second and in full, for the keyboard as for the pointer.
  const when = `Given ${exactTime(created)}\nin ${order.workspacePath}`;
  // Its task keys and the model MANTRI ran on, then find, past cards and set aside (reading.js).
  return `<div class="card-top"><span class="chip ${state.colour}">${orderMark(record, "")}${state.word}</span>${kind ? ` ${kind} ` : ""}${newTag(record)}${keyChip(record)}<span class="mono clip" tabindex="0" role="note" data-key="card-when" aria-label="${escape(when)}" data-tip="${escape(when)}">${dayName(created)} · ${escape(lastFolder(order.workspacePath))}</span>${modelChip(record)}<span class="spacer"></span>${pager}${headButtons(record)}${size}${iconButton("closeCard", "", "Close this order (Esc)", "close")}</div>
  ${findBar()}<h2 id="card-title"><span class="spoken">Your order: </span>${escape(order.text)}</h2>${askedOn(record)}${sentStrip(record, { where: "card" })}`;
}

function cardBody(record) {
  const { order } = record;
  // The newest of the reports in its thread, marked where it was revised (reading.js).
  if (cardVersions(record).length) return reportBody(record);
  if (isWaiting(record)) {
    return `<div class="fact">${ICONS.clock}<span>Waiting for MANTRI, who hears one order at a time and is busy with another. This order is taken up as soon as MANTRI is free.</span></div>`;
  }
  if (order.status === "running") {
    const stalls = court.stalls.filter((s) => s.orderID === order.id);
    const said = record.activity.findLast((a) => a.persona === "mantri" && a.kind === "said");
    const flag = stalls.length ? `<div class="fact bad">${ICONS.warning}<span>${escape(stallWords(stalls))}</span></div>` : "";
    return `${flag}${said ? proseOrPlain(said.text, { lay: markdown }) : '<div class="prose"><p>MANTRI has the order.</p></div>'}<p class="note">MANTRI's report will be here when the order ends.</p>`;
  }
  const hasFailed = order.status === "failed";
  const why = order.failure ? `<div class="fact ${hasFailed ? "bad" : ""}">${hasFailed ? ICONS.warning : ICONS.info}<span>${escape(order.failure)}</span></div>` : "";
  const note = hasFailed ? "There is no report. Activity shows what happened before it failed." : "There is no report for an order that was stopped.";
  const kept = keptUnder(order.id).length
    ? `<div class="fact">${ICONS.tray}<span>Work its tasks had written was kept aside, not brought into your folder.</span>${button("openPage", "kept", "Kept folders", { look: "button small" })}</div>`
    : "";
  return `${why}<p class="note">${note}</p>${kept}`;
}

/** Which tool each member ran on, and why the court switched one, if it did. Nothing for an order from before this was recorded. */
function cardTools(record) {
  const lines = toolsUsed(record);
  if (!lines.length) return "";
  const rows = lines
    .map(
      (l) =>
        `<li><b>${escape(nameOf(l.persona))}</b> <span class="mono">${escape(l.tools)}</span>${l.switches.map((s) => ` <span class="note">${escape(s)}</span>`).join("")}</li>`,
    )
    .join("");
  return `<fieldset class="tools-used"><legend>Tools used</legend><ul>${rows}</ul></fieldset>`;
}

function cardFoot(record) {
  const { order, delegations } = record;
  const report = shownReport(record);
  const state = orderState(record);
  const count = delegations.length ? ` <span class="mute">· ${plural(delegations.length, "task")}</span>` : "";
  // An order at work can be set aside to come back to later; one set aside is taken up again, not deleted.
  const end =
    order.status === "running"
      ? button("setOrderAside", order.id, "Set aside", { look: "button", name: "Set aside: stop for now, keep each task's copy and conversation" }) +
        button("stopOrder", order.id, `Stop order${keyCap("stopOrder")}`, { look: "button bad", name: "Stop order" })
      : order.status === "setAside"
        ? button("takeUpOrder", order.id, "Take up again", { look: "button main", name: "Take up again: each task goes on from where it stopped" })
        : button("askToDelete", order.id, "Delete…", { look: "button ghost", name: "Delete… this order" });
  const activity = panelsOpen().activity ? "" : button("toggleActivity", "", "Activity", { name: "Activity: show what happened, line by line", tip: "Show what happened, line by line" });
  // Every ended order's card can be put down: Got it, at the right. It is the one main button, unless
  // MANTRI's report asks something, when the answers are, and it only leaves the question for later.
  const isEnded = order.status !== "running";
  const asks = isEnded && !!closingAsk(record);
  const copy = report ? button("copyReport", order.id, `Copy report${keyCap("copyReport")}`, { look: isEnded ? "button" : "button main", name: "Copy report" }) : "";
  // A past card being read is put away first, with Back to the card or Escape.
  const gotIt = !isEnded || pastCardOnShow(record)
    ? ""
    : asks
      ? button("gotIt", order.id, "Answer later <kbd>⌘1</kbd>", { look: "button", name: "Answer later, above the order box or on this card" })
      : button("gotIt", order.id, "Got it <kbd>⌘1</kbd>", { look: order.status === "setAside" ? "button" : "button main", name: "Got it: on to what is next" });
  return `<span class="outcome">${orderMark(record)}<span>${state.ending}${count}</span></span>${end}${reuseButtons(record)}${activity}${copy}${gotIt}`;
}

/* ---------- The Merge card: a task's work held on its branch until the King merges or discards it ---------- */

function mergeOnShow() {
  return ui.card?.startsWith(MERGE_CARD) ? mergeOf(ui.card.slice(MERGE_CARD.length)) : null;
}

function drawMergeCard(room, merge) {
  const isNew = room.orderID !== ui.card;
  if (isNew) {
    room.drawnHTML = null;
    put(
      room,
      `<article class="card merge-card rises" role="dialog" aria-labelledby="card-title" tabindex="-1" data-key="card"><header id="card-head"></header>
      <div class="scroll" id="card-scroll" data-key="card-scroll" tabindex="0" role="region" aria-label="The work waiting to be merged"><div id="card-body"></div></div>
      <footer id="card-foot"></footer></article>`,
    );
    room.orderID = ui.card;
  }
  put("#card-head", mergeHead(merge));
  put("#card-body", mergeBody(merge));
  put("#card-foot", mergeFoot(merge));
  if (isNew) $(".card").focus({ preventScroll: true });
}

function mergeHead(merge) {
  const size = ui.isCardFull ? iconButton("resizeCard", "", "Make this smaller", "shrink") : iconButton("resizeCard", "", "Fill the window", "grow");
  return `<div class="card-top"><span class="chip ${merge.problem ? "red" : "cyan"}">${dot()}Merge</span><span class="mono clip" tabindex="0" role="note" aria-label="${escape(`${nameOf(merge.persona)} · ${merge.delegationID.slice(0, 8)}, in ${merge.workspacePath}`)}" data-tip="${escape(merge.workspacePath)}">${escape(nameOf(merge.persona))} · ${escape(merge.delegationID.slice(0, 8))} · ${escape(lastFolder(merge.workspacePath))}</span><span class="spacer"></span>${size}${iconButton("closeCard", "", "Close this card (Esc)", "close")}</div>
  <h2 id="card-title"><span class="spoken">Ready to merge: </span>${escape(merge.summary)}</h2>`;
}

/** Lines added and removed, as "+12 −3". */
const lineCounts = (added, removed) => `<span class="plus">+${added}</span> <span class="minus">−${removed}</span>`;

function mergeBody(merge) {
  const who = nameOf(merge.persona);
  const under = mergesUnder(merge);
  const over = mergesOver(merge.delegationID);
  const others = (merges) => `<ul class="merge-list">${merges.map((m) => `<li>${button("openMerge", m.delegationID, escape(m.summary), { look: "text-button" })}</li>`).join("")}</ul>`;
  const builtOn = under.length
    ? `<section class="merge-part"><h3 class="label">Built on</h3><p class="note">This task started from earlier work of the same order that waits too, so merging it brings that in as well:</p>${others(under)}</section>`
    : "";
  const builtOver = over.length
    ? `<div class="fact">${ICONS.tray}<span>Later work of this order was built on this, so it holds this work too. Merging here brings in only this, and that work stays waiting. Discarding this discards that too.</span></div>${others(over)}`
    : "";
  const problem = merge.problem ? `<div class="fact bad">${ICONS.warning}<span>It could not be merged, and your folder was left as it was: ${escape(merge.problem)}</span></div>` : "";
  return `${problem}${builtOver}
  <div class="you-asked"><p class="label">Your order</p><p>${escape(merge.orderText)}</p></div>${risksPart(merge, who)}${reviewPart(merge)}${builtOn}
  <section class="merge-part"><h3 class="label">Why</h3>${merge.why ? proseOrPlain(merge.why, { folder: recordOf(merge.orderID)?.order.workspacePath }) : `<div class="prose"><p class="note">${escape(who)} handed nothing back in words.</p></div>`}</section>
  ${kingsStepsPart(taskOf(merge.delegationID) || { id: merge.delegationID, orderID: merge.orderID, persona: merge.persona }, "Yours to do once it is merged")}
  ${changedFiles(merge.files, `What changed${under.length ? ", with the work it was built on" : ""}`, "No file is changed against what the task started from.", heldChangesPart(merge))}
  ${checks(merge, who)}
  <p class="path">Commit ${escape(merge.commit)} on branch ${escape(merge.branch)}. Nothing is merged into your folder before you choose.</p>`;
}

/** How much each risk weighs, in words: the words carry it, the colour only repeats them. */
const RISK_WEIGHTS = { high: "High", medium: "Medium", low: "Low" };

/** What could go wrong once the work is merged, weightiest first, each with why in one line; or one line saying nothing stands out. */
function risksPart(merge, who) {
  const risks = merge.risks || [];
  const head = `<h3 class="label">Risks</h3>`;
  if (!risks.length) {
    return `<section class="merge-part risks">${head}<p class="note">Nothing stands out as a risk, by the files it changes and what ${escape(who)} said.</p></section>`;
  }
  const rows = risks
    .map((r) => {
      const weight = RISK_WEIGHTS[r.level] || "Medium";
      const named = r.byMember ? `<span class="mute"> · named by ${escape(who)}</span>` : "";
      return `<li class="risk ${r.level}"><span class="weight">${weight}</span><span><b>${escape(r.name)}</b>${named}<br><span class="why">${r.byMember ? inline(r.reason) : escape(r.reason)}</span></span></li>`;
    })
    .join("");
  return `<section class="merge-part risks">${head}<ul class="risk-list">${rows}</ul></section>`;
}

/* ---------- ACHARYA's review: a second, careful reading that only advises ---------- */

/** What each word of the reviewer's is shown as, and how it is marked. */
const VERDICTS = {
  sound: { words: "Fit to merge as it is", look: "sound" },
  needsChanges: { words: "Fit to merge once the findings are put right", look: "changes" },
  doNotMerge: { words: "Not fit to merge", look: "against" },
};

/** The review part of a Merge card: a way to ask for one, the one under way, or its word and findings. */
function reviewPart(merge) {
  const id = merge.delegationID;
  const review = merge.review;
  const who = escape(nameOf(review?.reviewer ?? "acharya"));
  const off = ui.answered.has(id) ? answeredWhy(id) : ui.askedReview.has(id) ? `${nameOf(review?.reviewer ?? "acharya")} has been asked already.` : "";
  const again = (label) => button("reviewWork", id, label, { look: "button small", off });
  const head = `<h3 class="label">${who}'s review</h3>`;
  if (ui.askedReview.has(id) && review?.state !== "underway") {
    return `<section class="merge-part review" aria-live="polite">${head}<p class="note">Asking ${who} to review the work…</p></section>`;
  }
  if (!review) {
    return `<section class="merge-part review">${head}<div class="fact">${ICONS.find}<span>A second, careful reading before you decide. ${who} only reads: it changes nothing and merges nothing.</span>${again(`Ask ${who} to review`)}</div></section>`;
  }
  if (review.state === "underway") {
    const why = review.byFolder ? ", as this folder asks" : "";
    return `<section class="merge-part review" aria-live="polite">${head}<div class="fact">${ICONS.clock}<span>${who} is reading the work${why}. Its word will be here; you need not wait for it.</span>${button("stopReview", id, "Stop the review", { look: "text-button" })}</div></section>`;
  }
  if (review.state === "unfinished") {
    return `<section class="merge-part review">${head}<div class="fact bad">${ICONS.warning}<span>The review did not finish: ${escape(review.problem || "it ended early.")}</span>${again("Review again")}</div></section>`;
  }
  const verdict = VERDICTS[review.verdict] ?? { words: `${who} gave no clear word on merging`, look: "unclear" };
  const findings = review.findings.length
    ? `<ol class="merge-list findings">${review.findings.map((f) => `<li>${inline(f)}</li>`).join("")}</ol>`
    : `<p class="note">${who} found nothing to put right.</p>`;
  const note = review.note ? proseOrPlain(review.note, { lay: markdown, folder: recordOf(merge.orderID)?.order.workspacePath }) : "";
  const stale = review.commit !== merge.commit ? ` The work has moved on since, to ${escape(merge.commit)}.` : "";
  return `<section class="merge-part review">${head}<p class="verdict ${verdict.look}" role="status">${verdict.words}</p>${findings}${note}
  <p class="path">Read at commit ${escape(review.commit)}${review.byFolder ? ", as this folder asks" : ""}.${stale} ${merge.awaitsReview ? "" : "It only advises: the choice is yours."} ${again("Review again")}</p></section>`;
}

/** The "What changed" part of a Merge card or of a delivery's note: each file with its lines added and removed. */
function changedFiles(files, title, none, more = "") {
  const counted = files.filter((f) => f.added != null);
  const added = counted.reduce((sum, f) => sum + f.added, 0);
  const removed = counted.reduce((sum, f) => sum + f.removed, 0);
  const rows = files
    .map((f) => `<li><span class="mono clip" tabindex="0" role="note" data-tip="${escape(f.path)}">${escape(f.path)}</span><span class="spacer"></span><span class="mono">${f.added == null ? '<span class="mute">not counted in lines</span>' : lineCounts(f.added, f.removed)}</span></li>`)
    .join("");
  return `<section class="merge-part"><h3 class="label">${title} <span class="mono">${plural(files.length, "file")} · ${lineCounts(added, removed)}</span></h3>${rows ? `<ul class="merge-files">${rows}</ul>` : `<p class="note">${none}</p>`}${more}</section>`;
}

/** What the member said it checked and did not, each as it said it. */
function checks({ checked, notChecked }, who) {
  const list = (items, none) => (items.length ? `<ul class="merge-list">${items.map((i) => `<li>${inline(i)}</li>`).join("")}</ul>` : `<p class="note">${none}</p>`);
  return `<section class="merge-part"><h3 class="label">Checked</h3>${list(checked, `${escape(who)} did not say what it checked.`)}</section>
  <section class="merge-part"><h3 class="label">Not checked</h3>${list(notChecked, `${escape(who)} did not say what it left unchecked.`)}</section>`;
}

/* ---------- Held work's changes, line by line: only read, never run ---------- */

/** The button that opens the changes on the Merge card, and the changes once the court has read them. */
function heldChangesPart(merge) {
  const id = merge.delegationID;
  if (!merge.files.length) return "";
  const isShown = !!ui.showsChanges[id];
  const toggle = button("toggleChanges", id, isShown ? "Hide the changes" : "Read the changes, line by line", {
    look: "text-button",
    more: `aria-expanded="${isShown}"`,
  });
  if (!isShown) return `<div class="changes-toggle">${toggle}</div>`;
  const read = court.heldChanges[id];
  const shown = !read
    ? '<p class="note">Reading the changes…</p>'
    : read.problem
      ? `<div class="fact bad">${ICONS.warning}<span>The changes could not be read: ${escape(read.problem)}</span></div>`
      : changesHTML(read, merge.branch);
  return `<div class="changes-toggle">${toggle}</div><div class="held-changes" role="group" aria-label="The changes, line by line">${shown}</div>`;
}

/** Drawn once for each reading: a long change is many lines. */
const CHANGES_HTML = new WeakMap();
function changesHTML(read, branch) {
  if (CHANGES_HTML.has(read)) return CHANGES_HTML.get(read);
  const cut = read.isCut ? `<p class="note">Some of it is too long to show here. All of it is on branch ${escape(branch)}.</p>` : "";
  const files = read.files
    .map((f) => {
      const lines =
        f.lines == null
          ? `<p class="note">${f.isBinary ? "Git does not show this file in lines." : "Too long to show here."}</p>`
          : f.lines === ""
            ? '<p class="note">No line changed: only how the file is kept.</p>'
            : `<pre class="diff" tabindex="0" role="region" aria-label="${escape(`Changes to ${f.path}`)}">${diffLines(f.lines)}</pre>`;
      return `<section class="diff-file"><h4 class="mono clip" data-tip="${escape(f.path)}">${escape(f.path)}</h4>${lines}</section>`;
    })
    .join("");
  const html = cut + files;
  CHANGES_HTML.set(read, html);
  return html;
}

/** One line to a row, marked by what it is: a place in the file, a line added, a line removed, or one around them. */
function diffLines(text) {
  const kinds = { "@": "at", "+": "added", "-": "removed", "\\": "aside" };
  return text
    .split("\n")
    .map((line) => `<span class="${kinds[line[0]] || "around"}">${escape(line) || " "}</span>`)
    .join("");
}

/** Why a Merge card's buttons are off once the King has said to merge or to discard it. */
const answeredWhy = (id) => (ui.answered.get(id) === "merge" ? "It is being merged." : "It is being discarded.");

function mergeFoot(merge) {
  const id = merge.delegationID;
  const isAnswered = ui.answered.has(id);
  const busy = isAnswered ? answeredWhy(id) : "";
  const mergeWords = ui.answered.get(id) === "merge" ? "Merging…" : merge.problem ? "Try merging again" : "Seal and merge";
  const under = mergesUnder(merge).length;
  const what = under ? `it and the ${plural(under, "earlier task")} it was built on` : "it";
  const over = mergesOver(id).length;
  const after = afterMerge(merge);
  const reading = merge.review?.state === "underway" ? `<span class="after-merge">${escape(nameOf(merge.review.reviewer))} is still reading: merging now stops the review.</span>` : "";
  const waits = merge.awaitsReview ? `<span class="after-merge">This folder waits for ${escape(nameOf(merge.review?.reviewer || "acharya"))}'s word before merging.</span>` : "";
  const note = (after ? `<span class="after-merge ${after.ends ? "ends" : "goes-on"}">${after.words}</span>` : "") + reading + waits;
  return `<span class="outcome">${dot(merge.problem ? "red" : "cyan")}<span class="said"><span>Merging brings ${what} into ${escape(lastFolder(merge.workspacePath))}</span>${note}</span></span>${button(over ? "askToDiscard" : "discardWork", id, "Discard", {
    look: "button ghost",
    name: "Discard: do not merge; keep the work under Kept folders",
    tip: over ? "Do not merge this, nor the later work built on it. It all stays on its branches, under Kept folders." : "Do not merge. The work stays on its branch, under Kept folders.",
    off: busy,
  })}${
    merge.awaitsReview && !isAnswered
      ? button("askToMergeWithoutReview", id, `Merge without ${escape(nameOf(merge.review?.reviewer || "acharya"))}'s word`, { look: "button", off: busy })
      : button("mergeWork", id, mergeWords, { look: "button main", off: busy })
  }`;
}

/** Whether merging this ends its order or the order carries on, told beside the Merge button.
    Nothing more is set going by the merge itself: the order goes on only if it was going on. */
function afterMerge(merge) {
  const record = recordOf(merge.orderID);
  if (!record) return null;
  const brought = new Set([merge.delegationID, ...mergesUnder(merge).map((m) => m.delegationID)]);
  const left = court.waitingMerges.filter((m) => m.orderID === merge.orderID && !brought.has(m.delegationID)).length;
  if (record.order.status === "running") {
    const atWork = record.delegations.filter((t) => t.status === "running").length;
    return { ends: false, words: atWork ? `The order carries on: ${plural(atWork, "task")} still at work.` : "The order carries on: MANTRI is still on it." };
  }
  if (left) return { ends: false, words: `The order carries on: ${plural(left, "more piece")} of its work ${left === 1 ? "waits" : "wait"} for your word.` };
  return { ends: true, words: "This ends the order: nothing else of it is at work or waiting." };
}

/* ---------- What was delivered: merged or kept, by the King or on its own, with the same facts ---------- */

function deliveryOnShow() {
  if (!ui.card?.startsWith(DELIVERY_CARD)) return null;
  const task = taskOf(ui.card.slice(DELIVERY_CARD.length));
  return task?.delivery ? task : null;
}

/** How a task's work was delivered, in a few words. */
function deliveryWords({ delivery: d }) {
  const folder = escape(lastFolder(d.workspacePath));
  if (d.way === "merged") return d.byKing ? `Merged into ${folder} by you` : `Merged into ${folder} on its own`;
  return d.byKing ? `Not merged, at your word; kept on ${escape(d.branch)}` : `Could not be merged on its own; kept on ${escape(d.branch)}`;
}

/** What its checks rest on. The court runs none: they are as the member stated them. */
function checksWords(task) {
  const { checked, notChecked } = task.delivery;
  const who = escape(nameOf(task.persona));
  if (!checked.length && !notChecked.length) return `${who} did not say what it checked`;
  return `Checks as ${who} stated: ${checked.length} done, ${notChecked.length} not`;
}

/** The delivered row of a task that has ended: merged or kept, and what its checks rest on. Work still held waits for the King. */
function deliveredRow(task) {
  if (mergeOf(task.id)) return `<div class="delivered">${ICONS.tray}<span><b>Not delivered yet</b> · it waits for your word on its Merge card</span></div>`;
  if (!task.delivery) return "";
  const yours = task.delivery.way === "merged" ? kingsStepsOf(task).length : 0;
  return `<div class="delivered">${ICONS.tray}<span><b>${deliveryWords(task)}</b> · ${checksWords(task)}${yours ? ` · ${yours === 1 ? "one step" : `${yours} steps`} left for you` : ""}</span>${button("openDelivery", task.id, "What was delivered", {
    look: "button small",
    name: `What was delivered: ${task.summary}`,
  })}</div>`;
}

function drawDeliveryCard(room, task) {
  const isNew = room.orderID !== ui.card;
  if (isNew) {
    room.drawnHTML = null;
    put(
      room,
      `<article class="card merge-card rises" role="dialog" aria-labelledby="card-title" tabindex="-1" data-key="card"><header id="card-head"></header>
      <div class="scroll" id="card-scroll" data-key="card-scroll" tabindex="0" role="region" aria-label="The work that was delivered"><div id="card-body"></div></div>
      <footer id="card-foot"></footer></article>`,
    );
    room.orderID = ui.card;
  }
  const d = task.delivery;
  const isMerged = d.way === "merged";
  const size = ui.isCardFull ? iconButton("resizeCard", "", "Make this smaller", "shrink") : iconButton("resizeCard", "", "Fill the window", "grow");
  const title = isMerged ? (d.byKing ? "Merged by you" : "Merged on its own") : "Not merged";
  put(
    "#card-head",
    `<div class="card-top"><span class="kind for-note">Note</span><span class="chip ${isMerged ? "cyan" : ""}">${dot()}${isMerged ? "Merged" : "Kept"}</span><span class="mono clip" tabindex="0" role="note" aria-label="${escape(`${nameOf(task.persona)} · ${task.id.slice(0, 8)}, in ${d.workspacePath}`)}" data-tip="${escape(d.workspacePath)}">${escape(nameOf(task.persona))} · ${escape(task.id.slice(0, 8))} · ${escape(lastFolder(d.workspacePath))}</span><span class="spacer"></span>${size}${iconButton("closeCard", "", "Close this card (Esc)", "close")}</div>
  <h2 id="card-title">${title}: ${escape(task.summary)}</h2>`,
  );
  const who = nameOf(task.persona);
  const order = recordOf(task.orderID)?.order.text;
  put(
    "#card-body",
    `${order ? `<div class="you-asked"><p class="label">Your order</p><p>${escape(order)}</p></div>` : ""}
  <section class="merge-part"><h3 class="label">Why</h3>${task.result ? proseOrPlain(task.result, { folder: recordOf(task.orderID)?.order.workspacePath }) : `<div class="prose"><p class="note">${escape(who)} handed nothing back in words.</p></div>`}</section>
  ${isMerged ? kingsStepsPart(task, "Yours to do now") : ""}
  ${changedFiles(d.files, "What changed", "No file change was counted.")}
  ${checks(d, who)}
  <p class="note">These are as ${escape(who)} stated them: the court ran no check of its own.</p>
  <p class="path">Commit ${escape(d.commit)}, from branch ${escape(d.branch)}.</p>`,
  );
  const how = isMerged
    ? d.byKing
      ? `You merged it into ${escape(lastFolder(d.workspacePath))}`
      : `It went into ${escape(lastFolder(d.workspacePath))} on its own: this folder does not hold work for your seal`
    : d.byKing
      ? "You chose not to merge it. It is kept under Kept folders"
      : "It could not be merged on its own. It is kept under Kept folders";
  const done = ui.kingsSteps.includes(task.id) ? button("doneKingsSteps", task.id, "I have done them", { look: "button", name: "I have done the steps left for me" }) : "";
  put("#card-foot", `<span class="outcome">${dot(isMerged ? "cyan" : "")}<span>${how}</span></span>${done}${button("closeCard", "", "Got it", { look: "button main", name: "Got it: close this note" })}`);
  if (isNew) $(".card").focus({ preventScroll: true });
}

/** For a step of a plan given out as a task: whose plan it was, and what it waited for. */
function partOfRow(task) {
  if (!task.partOf) return "";
  const proposer = taskOf(task.partOf);
  const waits = partWaits(task);
  const waited = waits.length ? ` It ${task.status === "waiting" ? "waits" : "waited"} for ${escape(waitNames(waits, { withSummary: true }))}.` : " It waited for nothing.";
  return `<p class="note part-of">A step of ${proposer ? `${escape(taskKey(proposer))}'s` : "an"} approved plan.${waited}</p>`;
}

/** One task: who did it, what was handed back and where its files are. Its details open in place. */
function taskRow(record, task) {
  const stall = stallOf(task.id);
  const state = taskState(task);
  const asking = questionOf(task.id);
  const isStuck = record.order.status === "running" && droppedWaits(task).length > 0;
  const colour = stall ? "red" : asking || isStuck ? "violet" : state.colour;
  const who = nameOf(task.persona);
  const isRunning = task.status === "running" && record.order.status === "running";
  const result = task.result
    ? proseOrPlain(task.result)
    : isRunning
      ? `<p class="note">Not handed back yet. Now: <span class="mono">${escapeCommand(personaState(task.persona).detail)}</span></p>`
      : task.status === "waiting"
        ? `<p class="note">Not started yet. ${escape(partWaitWords(task))}.</p>`
        : '<p class="note">Nothing was handed back.</p>';
  const isKept = court.keptWorktrees.some((k) => k.delegationID === task.id);
  const way = mergeOf(task.id)
    ? button("openMerge", task.id, "Review", { look: "button small main", name: `Review the work to merge: ${task.summary}` })
    : isKept
      ? button("openPage", "kept", "Kept folders", { look: "button small" })
      : "";
  const outcome = task.outcome ? `<div class="fact">${ICONS.tray}<span>${escape(task.outcome)}</span>${way}</div>` : "";
  const flag = stall ? `<div class="fact bad">${ICONS.warning}<span>${escape(stallWords([stall]))}</span></div>` : "";
  const copy = task.result ? button("copyResult", task.id, "Copy result", { look: "button small", name: `Copy result: ${who}, ${task.summary}` }) : "";
  const open = button("openTask", `${record.order.id}|${task.id}`, isRunning ? "Open its work and talk to it" : "Open its work", {
    look: "button small",
    name: `Open its work: ${who}, ${task.summary}`,
  });
  // Stop it, finish it now, or try it again (record.js).
  const actions = open + copy + taskActionButtons(record, task);
  return `<details data-opens="${escape(task.id)}" ${ui.opened[task.id] ? "open" : ""}><summary data-key="task:${escape(task.id)}"><span class="emblem ${colour}">${emblem(task.persona, 0.1)}</span><b>${escape(who)}</b><span class="key mono">${escape(taskKey(task))}</span><span class="clip">${escape(task.summary)}</span><span class="spacer"></span><span class="mono ${colour}">${stall ? "gone quiet" : asking ? "awaits your word" : isStuck ? "needs your choice" : state.word.toLowerCase()}</span><span class="chevron">${ICONS.down}</span></summary><div class="task-body">
    ${flag}${result}${task.status === "running" || task.status === "waiting" ? "" : deliveredRow(task)}${outcome}${taskActions(task)}${partOfRow(task)}
    <div><p class="label">The brief</p><p class="note brief">${escape(task.brief)}</p></div>
    <p class="path">Task ${escape(taskKey(task))} (${escape(task.id)})${task.branch ? `, on branch ${escape(task.branch)}` : ""}</p>
    ${actions ? `<div class="actions">${actions}</div>` : ""}</div></details>`;
}
