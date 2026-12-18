"use strict";
/* Typing to MANTRI, beyond the box itself: the words left in a box are kept
   through a restart; ↑ in the empty box brings back the last order; an order
   given while MANTRI's tool is still being looked for, as it is at launch,
   waits in its box and goes once the tool is ready; and the box has the
   keyboard from the start.

   It comes after window.js, whose `ui`, `send` and `post` it uses. */

/** The box that `ui.draft` belongs to. A card's reply box would have a name of its own. */
const ORDER_BOX = "order";

/** The words each box held when the app last heard of them, so it is told only of a change.
    The app gave the page what it kept from the last launch before any script ran. */
const keptDrafts = { ...(window.launchDrafts || {}) };

/** Has the app keep a box's words, so they are there after a restart. */
function keepDraft(box, text) {
  if ((keptDrafts[box] || "") === text) return;
  keptDrafts[box] = text;
  post("keepDraft", { box, text });
}

/* ---------- A card's reply box ---------- */

/** Each card's reply box is kept as a box of its own, named by where its words go (`replyTarget` in thread.js). */
const REPLY_BOX = "reply:";

/** Has the app keep what is written in each card's reply box, as the order box's words are kept. */
function keepReplies() {
  for (const [key, text] of Object.entries(ui.replies)) keepDraft(REPLY_BOX + key, text || "");
}

/** Once the court is first heard, forgets the words kept for a reply that can no longer go anywhere:
    to an order or a task no longer on record. Words for a task that has ended stay: the card's
    note shows them, and a follow-up on its order takes them over (drawReply in thread.js). */
let repliesChecked = false;
function forgetGoneReplies() {
  if (repliesChecked || !court.isLoaded) return;
  repliesChecked = true;
  for (const key of Object.keys(ui.replies)) {
    const [kind, id] = [key.slice(0, key.indexOf(":")), key.slice(key.indexOf(":") + 1)];
    const isOnRecord = kind === "order" ? !!recordOf(id) : kind !== "task" || court.records.some((r) => r.delegations.some((d) => d.id === id));
    const isGone = !isOnRecord;
    if (!isGone) continue;
    delete ui.replies[key];
    keepDraft(REPLY_BOX + key, "");
  }
}

/* ---------- An order given while the court is starting ---------- */

/** MANTRI's tool is being looked for: at launch, or on a check asked for since. */
function isStarting() {
  return !court.isLoaded || isChecking() || !!court.readiness.unknown;
}

const WAITING_WORDS = "Your order goes to MANTRI as soon as it is ready.";

/** Holds an order back until the court can take it, if it is only starting. Says whether it did. */
function holdUntilReady() {
  ui.waitsToGo = isStarting();
  if (ui.waitsToGo) tell(WAITING_WORDS);
  return ui.waitsToGo;
}

/** With every drawing: gives an order that was held back once nothing stands in its way,
    or leaves it in its box when what stands there will not clear by itself. */
function sendWhenReady() {
  if (!ui.waitsToGo) return;
  if (orderBlocker()) {
    if (!isStarting()) ui.waitsToGo = false;
    return;
  }
  const text = ui.draft.trim();
  ui.waitsToGo = false;
  ui.draft = "";
  if (!text) return;
  // The files waiting in the box go with it, as with an order given at once (attach.js).
  const attachments = takeAttachments(text);
  send({ issueOrder: attachments ? { text, attachments } : { text } });
}

/* ---------- The order box ---------- */

const orderText = $("#order-text");

// What is typed after an order was held back is a change of mind: it waits for Return again.
orderText.addEventListener("input", () => {
  if (!ui.waitsToGo) return;
  ui.waitsToGo = false;
  draw();
});

// ↑ in the empty box brings back the last order, to give again or to change.
orderText.addEventListener("keydown", (event) => {
  const { key, isComposing, altKey, metaKey, ctrlKey, shiftKey } = event;
  if (key !== "ArrowUp" || isComposing || altKey || metaKey || ctrlKey || shiftKey || ui.draft) return;
  const last = court.records.at(-1)?.order.text;
  if (!last) return;
  event.preventDefault();
  ui.draft = last;
  drawOrderBox();
  orderText.setSelectionRange(last.length, last.length);
});

// ⌘= makes the page larger, as ⌘+ in the View menu does, for a keyboard where + needs Shift.
document.addEventListener("keydown", (event) => {
  const { key, metaKey, altKey, ctrlKey, shiftKey } = event;
  if (key !== "=" || !metaKey || altKey || ctrlKey || shiftKey) return;
  event.preventDefault();
  post("changePageSize", { _0: "larger" });
});

/* ---------- Start ---------- */

// The words left in the box last time, and the keyboard in the box, before the court is even heard:
// what is typed while it starts is not lost.
ui.draft = keptDrafts[ORDER_BOX] || "";
for (const [box, text] of Object.entries(keptDrafts)) {
  if (box.startsWith(REPLY_BOX) && text) ui.replies[box.slice(REPLY_BOX.length)] = text;
}
drawOrderBox();
orderText.focus({ preventScroll: true });
