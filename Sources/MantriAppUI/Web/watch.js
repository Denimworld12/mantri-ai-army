"use strict";
/* The court at work, on one page: every member at work on a task now, each
   with its newest steps, the words it is writing, and what it has used so far:
   the tool and model it runs on, how many steps it has taken, how many edits
   to how many files, and how long it has been at it. It follows the work as it
   goes.

   The window holds the whole activity of one order only (state.js), so this
   page keeps its own short account of each task at work: it asks the court for
   each running order's record once, counts what is there, keeps the newest
   lines, and then counts each new line as it comes.

   Also here: a figure on the court and its task's row in the Orders panel
   point at each other. Resting the pointer on either, or bringing the
   keyboard's focus to it, lights the other. */

/** How many of a task's newest lines the page shows. */
const WATCH_LINES = 6;

/** What the page knows of each piece of work, by writingKey(order, task): {steps, edits, files, lines}. */
const watch = {
  /** Orders whose record has been asked for, for the page. */
  asked: new Set(),
  /** Orders whose record has come: their lines from now on are counted as they come. */
  loaded: new Set(),
  tally: {},
};

/** Starts the count again: the court has been sent whole, so what was counted may no longer hold. */
function forgetWatch() {
  watch.asked.clear();
  watch.loaded.clear();
  watch.tally = {};
}

const newTally = () => ({ steps: 0, edits: 0, files: new Set(), lines: [] });

/** Counts one line of work, and keeps it among the newest. */
function countLine(tally, line) {
  if (line.kind === "tool") {
    tally.steps += 1;
    if (isEditLine(line)) {
      tally.edits += 1;
      for (const path of editedPaths(line)) tally.files.add(path);
    }
  }
  if (line.kind === "tool" || line.kind === "refused" || line.kind === "said" || line.kind === "told" || line.kind === "steered") {
    tally.lines.push(line);
    if (tally.lines.length > WATCH_LINES) tally.lines.shift();
  }
}

/** A record has come whole (state.js): each piece of its work is counted from the start. */
function watchLoaded(record) {
  watch.asked.delete(record.order.id);
  if (record.order.status !== "running") return;
  watch.loaded.add(record.order.id);
  for (const key of Object.keys(watch.tally)) if (key.startsWith(`${record.order.id}|`)) delete watch.tally[key];
  for (const line of record.activity) {
    const key = writingKey(line.orderID, line.delegationID);
    countLine((watch.tally[key] ??= newTally()), line);
  }
}

/** A line has come (state.js): counted, once the order's record was counted, so nothing is counted twice. */
function watchHears(line) {
  if (!watch.loaded.has(line.orderID)) return;
  const key = writingKey(line.orderID, line.delegationID);
  countLine((watch.tally[key] ??= newTally()), line);
}

/** Asks for the record of each order at work that the page has not counted, while the page is open. */
function loadWatched() {
  if (ui.page !== "watch") return;
  for (const record of runningRecords()) {
    const id = record.order.id;
    if (watch.loaded.has(id) || watch.asked.has(id)) continue;
    watch.asked.add(id);
    send({ loadOrder: { orderID: id } });
  }
}

/** Who is at work now: MANTRI on each order it is turning over, and each task at work, in the order given. */
function atWork() {
  const working = [];
  for (const record of runningRecords()) {
    if (isWaiting(record)) continue;
    if (isMantrisTurnOn(record.order)) working.push({ record, task: null, persona: "mantri" });
    for (const task of record.delegations) {
      if (task.status === "running") working.push({ record, task, persona: task.persona });
    }
  }
  return working;
}

/** One newest line, as the page shows it. */
function watchLine(line) {
  const words =
    line.kind === "tool"
      ? `<span class="cmd mono">${escapeCommand(line.text.split("\n")[0])}</span>`
      : line.kind === "refused"
        ? `<span class="mono red">refused or failed</span> <span class="mono">${escapeCommand(line.text.split("\n")[0])}</span>`
        : line.kind === "said"
          ? `<span class="said">${inline(line.text.split("\n")[0])}</span>`
          : `<span class="mute mono">${line.kind === "steered" ? "MANTRI" : "King"} ›</span> <span>${inline(line.text.split("\n")[0])}</span>`;
  return `<li class="is-${line.kind}">${words}${timeTag(toDate(line.at))}</li>`;
}

/** One member at work: who, on what, how it stands, what it has used so far, and its newest steps and words. */
function watchEntry({ record, task, persona }) {
  const who = nameOf(persona);
  const key = writingKey(record.order.id, task?.id);
  const tally = watch.tally[key];
  const isCounted = watch.loaded.has(record.order.id);
  const standing = task ? taskStanding(record, task) : { word: "Working", colour: "warm", look: "work" };
  const since = toDate(task ? task.startedAt : personaState("mantri").since);
  const tools = task ? taskTools(record, task).tools : orderTools(record);
  const used = isCounted
    ? [
        tools && escape(tools),
        plural(tally?.steps ?? 0, "step"),
        tally?.edits ? `${plural(tally.edits, "edit")} to ${plural(tally.files.size, "file")}` : "no edits",
        `${running(since)} at work`,
      ]
    : [tools && escape(tools), `${running(since)} at work`];
  const writing = writingOf(record.order.id, task?.id ?? null);
  const lines = (tally?.lines ?? []).map(watchLine);
  if (writing) lines.push(`<li class="is-writing"><span class="said">${inline(writing.split("\n").at(-1))}</span></li>`);
  const nothing = isCounted ? "Nothing yet." : "Fetching what it has done…";
  const label = task ? `${who}, ${taskKey(task)}: ${task.summary}` : `${who}, on the order: ${record.order.text}`;
  const open = button("openWork", `${record.order.id}|${task?.id || ""}`, task ? "Open its work" : "Open the order", {
    look: "button small",
    name: `${task ? "Open its work" : "Open the order"}: ${label}`,
  });
  return `<section class="watch-entry" aria-label="${escape(label)}" data-watch="${escape(key)}">
    <header><span class="emblem ${standing.colour}">${emblem(persona, 0.1)}</span><b>${escape(who)}</b>${task ? `<span class="key mono">${escape(taskKey(task))}</span>` : ""}<span class="clip">${escape(task ? task.summary : record.order.text)}</span><span class="spacer"></span><span class="mono ${standing.colour}">${lookMark(standing.look, standing.colour)} ${escape(standing.word.toLowerCase())}</span></header>
    <p class="used mono"><span class="spoken">Used so far: </span>${used.filter(Boolean).join(" · ")}</p>
    <ol class="watch-lines" aria-live="off">${lines.join("") || `<li class="none">${nothing}</li>`}</ol>
    <div class="actions">${open}</div></section>`;
}

/** The tools MANTRI's own part of an order ran on. */
function orderTools(record) {
  const uses = (record.toolUses || []).filter((u) => !u.delegationID);
  return [...new Set(uses.map((u) => toolName(u.backend) + (u.model ? ` (${u.model})` : "")))].join(", then ");
}

/** The page: every member at work, or a word that nobody is. */
function watchPage() {
  loadWatched();
  const working = atWork();
  const head = `<h2>The court at work</h2><p class="note">Every member at work now, with its newest steps and what it has used so far. It follows the work as it goes.</p>`;
  if (!working.length) return `<section class="watch" data-setting="watch">${head}<p class="note none">Nobody is at work now. Give an order, and its members show here as they take it up.</p></section>`;
  return `<section class="watch" data-setting="watch">${head}<p class="label">${plural(working.length, "member")} at work</p>${working.map(watchEntry).join("")}</section>`;
}

/* ---------- A figure and its row ---------- */

/** The task whose figure and row are lit together, while the pointer rests on one of them or the focus is on it. */
let linkedTask = null;

/** Lights the figure and the row of `id`, or puts them out with null. Called again after each drawing, as both are drawn anew. */
function linkTask(id) {
  linkedTask = id;
  Scene.point(id);
  for (const el of document.querySelectorAll(".is-linked")) {
    if (!id || (el.dataset.body ?? el.dataset.value?.split("|")[1]) !== id) el.classList.remove("is-linked");
  }
  if (!id) return;
  for (const el of document.querySelectorAll(`#bodies [data-body="${CSS.escape(id)}"], #orders .task-chip[data-action=openTask][data-value$="|${CSS.escape(id)}"]`)) {
    el.classList.add("is-linked");
  }
}
/** After a drawing: the new figure and row of the task lit are lit again; a task gone from the records is let go. */
function relink() {
  if (linkedTask) linkTask(taskOf(linkedTask) ? linkedTask : null);
}
/** What the pointer or the focus is on: a figure's task, or a task row's. */
function taskPointedAt(target) {
  const body = target?.closest?.("#bodies [data-body]");
  if (body) return taskOf(body.dataset.body) ? body.dataset.body : null;
  const chip = target?.closest?.("#orders .task-chip[data-action=openTask]");
  return chip ? chip.dataset.value.split("|")[1] : null;
}
for (const [kind, isOn] of [["pointerover", true], ["pointerout", false], ["focusin", true], ["focusout", false]]) {
  document.addEventListener(kind, (event) => {
    const id = taskPointedAt(event.target);
    if (!id) return;
    // Moving from a part of one to another part of the same is not leaving it.
    if (!isOn && taskPointedAt(event.relatedTarget) === id) return;
    if (!isOn && id !== linkedTask) return;
    linkTask(isOn ? id : null);
  });
}
