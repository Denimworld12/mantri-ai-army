"use strict";
/* Getting about the window from the keyboard in bigger steps than Tab:

   - F6 and ⇧F6 (or the keys the King gave them in Settings > Keyboard) move
     the focus from one part of the window to the next: the top bar, the
     notes for a new King, the figures, the order box, the card, the card's thread, the Activity and
     Orders panels, the terminal, or the settings' list and page. Coming back
     to a part brings the focus back to where it was in it.
   - In a list of orders, ↑ and ↓ go from row to row, Home and End to the ends,
     → reaches the row's own buttons (to a task's work, or to Review) and ←
     comes back; on a group's head, → and ← open and fold the group.
   - Page Up and Page Down scroll the open card while the King writes in a box
     beside it, so the words being answered can be read without leaving it.

   Loaded after window.js, whose keys call these. */

/** What Tab can reach. */
const STOPS = "button:not([disabled]), a[href], input:not([type=hidden]):not([disabled]), select:not([disabled]), textarea:not([disabled]), summary, [tabindex]:not([tabindex='-1'])";

/** Seen, and not in a part of the window that is put away or made inert. */
const isUsable = (el) => !!el?.isConnected && el.checkVisibility() && !el.closest("[inert]") && !el.disabled;
const firstStop = (within) => [...(within?.querySelectorAll(STOPS) || [])].find(isUsable) || null;

/* ---------- F6: from part to part ---------- */

/** The parts of the window, in the order F6 goes through them. `area` is the part; `entry` where the focus goes in it
    the first time; `holds` whether the focus is in it, for a part that has another inside it. */
const REGIONS = [
  { id: "settingsList", area: () => $("#page nav"), entry: () => $("#page nav [aria-current=true]") || $("#find-setting") },
  { id: "settingsPage", area: () => $("#page > .scroll"), entry: () => firstStop($("#page-body")) },
  { id: "bar", area: () => $("#bar"), entry: () => firstStop($("#bar")) },
  { id: "notices", area: () => $("#notices"), entry: () => firstStop($("#notices")) },
  { id: "welcome", area: () => $("#welcome"), entry: () => firstStop($("#welcome")) },
  { id: "court", area: () => $("#bodies"), entry: () => firstStop($("#bodies")) },
  {
    id: "card",
    area: () => $("#card-room .card"),
    entry: () => (readsChronicle() ? $("#card-chronicle") : $("#card-scroll")),
    holds: (el) => $("#card-room .card")?.contains(el) && !$("#card-thread")?.contains(el),
  },
  { id: "thread", area: () => $("#card-thread"), entry: () => [$("#reply-text"), $("#thread-rows"), firstStop($("#card-thread"))].find(isUsable) },
  { id: "box", area: () => $("#talk"), entry: () => (isUsable($("#order-text")) ? $("#order-text") : firstStop($("#talk"))) },
  { id: "activity", area: () => $("#activity"), entry: () => (isUsable($("#log")) ? $("#log") : firstStop($("#activity"))) },
  {
    id: "orders",
    area: () => $("#orders"),
    entry: () => [$("#orders [data-list] [aria-current=true]"), $("#orders [data-list] .row"), firstStop($("#orders .panel"))].find(isUsable),
  },
  { id: "allowance", area: () => $("#allowance"), entry: () => firstStop($("#allowance")) },
  { id: "terminal", area: () => $("#terminal"), entry: () => $("#terminal .xterm-helper-textarea") || firstStop($("#terminal")) },
];

/** Where the focus last was in each part, by the part's id. */
const lastInRegion = {};

const regionHolding = (el) => REGIONS.find((r) => (r.holds ? r.holds(el) : r.area()?.contains(el)));

document.addEventListener("focusin", ({ target }) => {
  const region = regionHolding(target);
  if (region) lastInRegion[region.id] = target;
});

/** Where the focus goes in a part: back where it was, or else its way in. Null for a part that is not there now. */
function placeIn(region) {
  if (!isUsable(region.area())) return null;
  const last = lastInRegion[region.id];
  if (isUsable(last) && regionHolding(last) === region) return last;
  const entry = region.entry();
  return isUsable(entry) ? entry : null;
}

/** Moves the focus to the next part of the window (step 1) or the one before (-1), round from the last to the first. */
function moveRegion(step) {
  // What stands in front of the rest keeps the keyboard until it is closed.
  if (ui.dialog || ui.search || finder.isOpen) return;
  const parts = REGIONS.map((r) => ({ region: r, place: placeIn(r) })).filter((p) => p.place);
  if (!parts.length) return;
  const at = parts.findIndex((p) => p.region === regionHolding(document.activeElement));
  const next = at < 0 ? (step > 0 ? 0 : parts.length - 1) : (at + step + parts.length) % parts.length;
  parts[next].place.focus();
}

/* ---------- Arrow keys in a list ---------- */

/** Moves along the list of orders the focus is in, by an arrow key, Home or End. False when the focus is in no such list. */
function moveInList(key) {
  const el = document.activeElement;
  const list = el?.closest("[data-list]");
  if (!list) return false;
  const stops = [...list.querySelectorAll(".row, .group-head")].filter(isUsable);
  const entry = el.closest(".order-entry");
  const row = el.matches(".row, .group-head") ? el : entry?.querySelector(".row");
  const at = stops.indexOf(row);
  if (at < 0) return false;
  const ways = entry ? [...entry.querySelectorAll(".row-ways button")].filter(isUsable) : [];
  const onWay = ways.indexOf(el);
  const isHead = el.matches(".group-head");
  const isOpen = el.getAttribute("aria-expanded") === "true";
  let to = null;
  if (key === "ArrowDown") to = stops[Math.min(at + 1, stops.length - 1)];
  else if (key === "ArrowUp") to = stops[Math.max(at - 1, 0)];
  else if (key === "Home") to = stops[0];
  else if (key === "End") to = stops.at(-1);
  else if (key === "ArrowRight" && isHead) {
    // A folded group opens; an open one goes on to its first row.
    if (isOpen) to = stops[at + 1];
    else toggleGroup(el);
  } else if (key === "ArrowRight") to = ways[onWay + 1] || ways.at(-1);
  else if (key === "ArrowLeft" && isHead) {
    if (isOpen) toggleGroup(el);
  } else if (key === "ArrowLeft") to = onWay > 0 ? ways[onWay - 1] : onWay === 0 ? row : row.closest(".order-group")?.querySelector(".group-head");
  else return false;
  if (isUsable(to)) to.focus();
  return true;
}

/** Opens or folds a group of the Orders panel from its head, which keeps the focus. */
function toggleGroup(head) {
  ACTIONS.foldGroup(head.dataset.value);
  draw();
}

/* ---------- Page Up and Page Down on the card ---------- */

/** Scrolls the open card by a page while the focus is in a box where the King writes. False when it is not. */
function pageTheCard(key) {
  const el = document.activeElement;
  const scroll = $("#card-scroll");
  if (!el?.matches("textarea, input:not([type=checkbox]):not([type=radio])") || !isUsable(scroll)) return false;
  // A page, less a line or two, so what was at the bottom is still seen at the top.
  const page = Math.max(40, scroll.clientHeight - 48);
  scroll.scrollTop += key === "PageDown" ? page : -page;
  return true;
}
