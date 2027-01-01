"use strict";
/* What makes the window usable without a mouse and without colour: the facts
   that a pointer finds by resting on something, which the keyboard's focus
   finds too; the ring that shows where the focus is, never cut off; and a
   mark for each state whose shape says what the colour says.

   The keyboard's focus is told from a click's by `usesKeys` (window.js): the
   last thing the King touched was a key, which is what :focus-visible means.

   A fact is put on an element as `data-tip`, never as `title`: a title is seen
   only by a pointer. The element must be one Tab reaches, and its name or its
   text must already say the fact, so a screen reader reads what is shown.
   In a long list (`data-roves`), Tab reaches the list itself, and the arrow
   keys go from one of its facts to the next, so a list of a thousand lines
   is one stop on the way round the window, not a thousand. */

/* ---------- Times to the second ---------- */

const exactTime = timeFormat({ weekday: "long", day: "numeric", month: "long", year: "numeric", hour: "numeric", minute: "2-digit", second: "2-digit" });

/* ---------- Marks: a state by shape as well as colour ---------- */

/** Each shape is drawn on a 10 by 10 square in the colour of the words around it. */
const MARK_SHAPES = {
  dot: '<circle cx="5" cy="5" r="3.3" fill="currentColor"/>',
  ring: '<circle cx="5" cy="5" r="3.2" stroke="currentColor" stroke-width="1.5"/>',
  check: '<path d="M1.6 5.3l2.3 2.3 4.5-5" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>',
  cross: '<path d="M2.2 2.2l5.6 5.6M7.8 2.2l-5.6 5.6" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/>',
  triangle: '<path d="M5 1.2l4.2 7.4H.8z" fill="currentColor"/>',
  square: '<rect x="1.7" y="1.7" width="6.6" height="6.6" rx="1" fill="currentColor"/>',
  diamond: '<path d="M5 .8L9.2 5 5 9.2.8 5z" fill="currentColor"/>',
  dash: '<path d="M2 5h6" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>',
};
/** The shape for each way the scene shows a member (Scene's looks). */
const LOOK_MARKS = { work: "dot", wait: "ring", ask: "diamond", done: "check", fail: "cross", flag: "triangle", stop: "square", idle: "dash", off: "dash" };
/** The colour each of those looks is drawn in, by its class. Settings > Appearance writes both out as a key. */
const LOOK_COLOURS = { work: "warm", wait: "cyan", ask: "violet", done: "cyan", fail: "red", flag: "red", stop: "mute", idle: "mute", off: "mute" };
/** The shape for each of ORDER_STATES. */
const ORDER_MARKS = { waiting: "ring", running: "dot", reported: "check", stopped: "square", failed: "cross", setAside: "dash" };

/** A state's mark. The words beside it name the state; the mark is a picture of it, so it is not read out. */
const statusMark = (shape, colour = "") =>
  `<svg class="mark ${colour}" data-mark="${shape}" viewBox="0 0 10 10" fill="none" aria-hidden="true">${MARK_SHAPES[shape]}</svg>`;
const lookMark = (look, colour) => statusMark(LOOK_MARKS[look] || "dash", colour);
/** An order's mark, in the colour of its state unless the colour comes from around it. */
const orderMark = (record, colour = orderState(record).colour) => statusMark(ORDER_MARKS[isWaiting(record) ? "waiting" : record.order.status], colour);

/* ---------- Tips: hover facts, for the keyboard too ---------- */

const Tip = (() => {
  const SHOW_AFTER = 500; // ms a pointer rests before a fact is shown
  let el = null; // the tip
  let anchor = null; // what it is shown for
  let dismissed = null; // the key or element whose tip Escape put away, until the focus moves on
  let waiting = 0;
  let pointer = { x: 0, y: 0 }; // where the pointer last was, in the window
  let byPointer = false; // the tip was brought out by a pointer at rest, not by the keyboard's focus

  const keyOf = (target) => target?.dataset.key || target;
  const canShow = (target) => target?.isConnected && target.dataset.tip && target.checkVisibility() && !target.closest("[inert]");

  function tip() {
    if (!el) {
      el = document.createElement("div");
      el.id = "tip";
      // What it says, the name of what it is about says already.
      el.setAttribute("aria-hidden", "true");
      el.hidden = true;
      $("#app").append(el);
    }
    return el;
  }

  /** Shows `target`'s fact: beside the pointer when a pointer brought it out, which it then follows, or else below `target`. */
  function show(target, isPointers = false) {
    clearTimeout(waiting);
    if (!canShow(target)) return hide();
    anchor = target;
    byPointer = isPointers;
    const box = tip();
    if (box.textContent !== target.dataset.tip) box.textContent = target.dataset.tip;
    box.hidden = false;
    place();
  }

  /** Puts the tip away. True if there was one to put away. */
  function hide() {
    clearTimeout(waiting);
    if (!anchor) return false;
    anchor = null;
    tip().hidden = true;
    return true;
  }

  /** Below what it is about, or above it when there is no room below; always inside the window.
      Why a button cannot be used is shown above it, where the eye already is, unless there is no room above.
      A tip a pointer brought out is placed the same way about the pointer, clear of its arrow. */
  function place() {
    const app = $("#app").getBoundingClientRect();
    const at = byPointer ? { left: pointer.x - 4, width: 8, top: pointer.y - 4, bottom: pointer.y + 14 } : anchor.getBoundingClientRect();
    const box = tip();
    const GAP = 8;
    const width = box.offsetWidth;
    const height = box.offsetHeight;
    const left = Math.max(8, Math.min(app.width - width - 8, at.left - app.left + at.width / 2 - width / 2));
    const below = at.bottom - app.top + GAP;
    const above = at.top - app.top - GAP - height;
    const isWhy = anchor.dataset.off !== undefined;
    box.classList.toggle("why", isWhy);
    const top = isWhy && above >= 8 ? above : below + height <= app.height - 8 ? below : Math.max(8, above);
    box.style.transform = `translate(${Math.round(left)}px,${Math.round(top)}px)`;
  }

  /** Escape: the tip goes, and stays away while the focus stays where it is.
      A tip a pointer brought out is not kept away from the keyboard's focus later. */
  function dismiss() {
    if (!anchor) return false;
    if (anchor === document.activeElement) dismissed = keyOf(anchor);
    return hide();
  }

  document.addEventListener("pointerover", ({ target, clientX, clientY }) => {
    pointer = { x: clientX, y: clientY };
    if (target.closest?.("#tip")) return clearTimeout(waiting);
    const over = target.closest?.("[data-tip]");
    if (over === anchor && anchor) return clearTimeout(waiting);
    clearTimeout(waiting);
    // A tip comes only once the pointer rests: one passing over a row of buttons brings out none of them.
    if (over) waiting = setTimeout(() => show(over, true), anchor ? 0 : SHOW_AFTER);
    // A pointer that leaves gets a moment to reach the tip itself.
    else if (anchor && anchor !== document.activeElement) waiting = setTimeout(hide, 150);
  });
  // The tip goes where the pointer goes, while it is over what the tip is about.
  document.addEventListener(
    "pointermove",
    ({ target, clientX, clientY }) => {
      pointer = { x: clientX, y: clientY };
      if (anchor && byPointer && anchor.contains(target)) place();
    },
    { passive: true },
  );
  document.documentElement.addEventListener("pointerleave", () => anchor !== document.activeElement && hide());
  document.addEventListener("pointerdown", ({ target }) => !target.closest?.("#tip") && hide());

  document.addEventListener("focusin", ({ target }) => {
    if (keyOf(target) !== dismissed) dismissed = null;
    if (target.dataset?.tip && usesKeys && !dismissed) show(target);
    else if (anchor && anchor !== target) hide();
  });
  document.addEventListener("focusout", ({ target, relatedTarget }) => {
    if (target === anchor && !relatedTarget?.dataset?.tip) hide();
  });

  // A region drawn again replaces what the tip was shown for: it follows the focus to the new one.
  new MutationObserver(() => {
    if (!anchor) return;
    if (anchor.isConnected) return canShow(anchor) ? place() : hide();
    const focused = document.activeElement;
    if (focused?.dataset?.tip && keyOf(focused) === keyOf(anchor) && usesKeys) show(focused);
    else hide();
  }).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["data-tip", "hidden", "inert"] });

  return { dismiss };
})();

/* ---------- Long lists: one Tab stop, and the arrow keys within ---------- */

/** The part of the window `el` is seen in: its box, cut by each list around it that scrolls, and by the window. */
function seenBox(el) {
  let { top, bottom } = el.getBoundingClientRect();
  bottom = Math.min(bottom, innerHeight);
  for (let around = el; around && around !== document.body; around = around.parentElement) {
    if (!/auto|scroll|hidden/.test(getComputedStyle(around).overflowY)) continue;
    const box = around.getBoundingClientRect();
    top = Math.max(top, box.top + around.clientTop);
    bottom = Math.min(bottom, box.top + around.clientTop + around.clientHeight);
  }
  return { top: Math.max(top, 0), bottom };
}

/** The newest of the list's items in sight, which is where the arrow keys start from the list itself:
    a log sits at its newest lines, and a step taken from there stays among what is seen. */
function newestInSight(list, items) {
  const seen = seenBox(list);
  const inSight = items.filter((el) => {
    const { top, bottom } = el.getBoundingClientRect();
    return bottom > seen.top && top < seen.bottom;
  });
  return items.indexOf(inSight.at(-1) || items.at(-1));
}

/** In a list marked `data-roves="selector"`, which Tab reaches, the arrow keys go from one of the items the
    selector names to the next, starting from the list itself at the newest one in sight; Home and End go to
    the first and the last. Each item has tabindex -1. Anything else in the list keeps its own keys, so from
    a line's button the arrow keys scroll the list as they would anywhere. */
document.addEventListener("keydown", (event) => {
  const list = event.target.closest?.("[data-roves]");
  if (!list || event.metaKey || event.altKey || event.ctrlKey || event.shiftKey) return;
  const isList = event.target === list;
  if (!isList && !event.target.matches(list.dataset.roves)) return;
  const items = [...list.querySelectorAll(list.dataset.roves)].filter((el) => el.checkVisibility());
  const at = isList ? null : items.indexOf(event.target);
  const step = (by) => (at === null ? newestInSight(list, items) : at + by);
  const to = { ArrowDown: step(1), ArrowUp: step(-1), Home: 0, End: items.length - 1 }[event.key];
  if (to === undefined || !items[to]) return;
  event.preventDefault();
  usesKeys = true;
  items[to].focus();
});

/* ---------- The focus ring, never cut off ---------- */

/** How far the ring reaches beyond what has the focus: 2px wide and 2px out (window.css), and a pixel to spare. */
const RING_REACH = 5;

/** Scrolls each list the focus is in just far enough to show the whole ring,
    since a list scrolls only the element itself into sight, not its ring. */
function showWholeRing(el) {
  for (let list = el.parentElement; list && list !== document.body; list = list.parentElement) {
    if (list.scrollHeight <= list.clientHeight && list.scrollWidth <= list.clientWidth) continue;
    const { overflowX, overflowY } = getComputedStyle(list);
    if (!/auto|scroll/.test(overflowX + overflowY)) continue;
    const box = el.getBoundingClientRect();
    const room = list.getBoundingClientRect();
    const top = room.top + list.clientTop;
    const bottom = top + list.clientHeight;
    if (box.top - RING_REACH < top) list.scrollTop -= top - (box.top - RING_REACH);
    else if (box.bottom + RING_REACH > bottom) list.scrollTop += Math.min(box.bottom + RING_REACH - bottom, box.top - RING_REACH - top);
  }
}
document.addEventListener("focusin", ({ target }) => {
  // Putting the focus back after a redraw (draw.js refocus) moves nothing.
  if (!usesKeys || isRefocusing || target === document.body) return;
  showWholeRing(target);
  // Once more after the page's own scrolling to the focus, which may come after this.
  setTimeout(() => document.activeElement === target && showWholeRing(target), 0);
});
