"use strict";
/* Where a task's time went, and everything said and done on it: two tabs of
   its record (record.js).

   Timeline: one lane for each kind of time, all on one clock that runs from
   the moment MANTRI gave the task out to the moment it ended, or, for work
   held for the King, to the King's click on it. Each lane says how long it
   took in all, and each stretch in it says when it began and ended, and why,
   when the pointer rests on it or the keyboard's focus comes to it.

   Most of the time is read from what the task's lines of activity are: a
   question put to the King waits on him until he answers, an interruption
   waits until his word, and the member's own steps are work. A step that
   runs the work's tests, build or linter is testing, until the next line.
   The court marks the lines where nothing else says so (`Activity.lane`): a
   pause before a task is tried again, its order set aside, its work brought
   in, and ACHARYA's review of held work. Records from before those marks
   count that time where the lines around it put it.

   History: every line of the task in the order it came, with who said or did
   it, the King or a member of the court. Runs of its member's steps fold into
   one line each; the Activity tab has them one by one.

   Loaded after record.js, whose tabs these join. */

/* ---------- The lanes ---------- */

/** The kinds of time a task's timeline shows, each in its own lane, in the order they stand. */
const TIME_LANES = [
  { id: "working", title: "At work", about: "Its member at work on it" },
  { id: "testing", title: "Testing", about: "Running the work's tests, build or linter" },
  { id: "review", title: "ACHARYA's review", about: "ACHARYA reading the held work before it is merged" },
  { id: "waiting", title: "Awaiting your word", about: "Waiting for your answer, your word after an interruption, or your click on held work" },
  { id: "queued", title: "In line", about: "Waiting its turn to run again: after an error, or while its order was set aside" },
  { id: "merging", title: "Bringing in", about: "Its work being brought into your folder" },
];

/** A step that runs the work's tests, build or linter, as the member wrote it ("Bash: swift test"). */
const TESTING_STEP =
  /(^|[\s;&|(])(swift (test|build)|xcodebuild|(npm|pnpm|yarn|bun)( run)? (test|lint|build|check|typecheck)|npx (jest|vitest|eslint|tsc)|jest|vitest|pytest|python3? -m (pytest|unittest)|go (test|vet|build)|cargo (test|check|clippy|build)|make (test|check|lint)|\.?\/?gradlew? (test|check|build)|mvn (test|verify)|rspec|phpunit|tsc|eslint|ruff|mypy|flake8|shellcheck|node --check)(\s|$)/;
/** A step's command: what follows its tool's name, or the whole line when it has no more than the name. */
const stepCommand = (text) => {
  const after = text.indexOf(": ");
  return after < 0 ? text : text.slice(after + 2);
};
const isTestingStep = (line) => line.kind === "tool" && TESTING_STEP.test(stepCommand(line.text));

/** How long a stretch of `ms` lasted, in the words the window uses for time that runs on (`elapsed`). */
function lasted(ms) {
  const seconds = Math.max(0, Math.floor(ms / 1000));
  const minutes = Math.floor(seconds / 60);
  if (minutes < 1) return `${seconds}s`;
  if (minutes < 60) return `${minutes}m ${seconds % 60}s`;
  return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
}

/** A line's words cut to one short line, for a stretch's cause. */
const shortLine = (text, most = 120) => {
  const line = String(text).replace(/\s+/g, " ").trim();
  return line.length > most ? `${line.slice(0, most - 1)}…` : line;
};

/** When the task was given out, in ms: as a rule when it started, but a step of a plan, given out to wait for
    others, starts its clock again when it starts work, and its first line says when it was given out. */
function givenAt(record, task) {
  const first = record.activity.find((line) => line.delegationID === task.id);
  return Math.min(+toDate(task.startedAt), first ? +toDate(first.at) : Infinity);
}

/** A task still at work, or a step of a plan still waiting to start, has not ended. */
const hasEnded = (task) => task.status !== "running" && task.status !== "waiting";

/** Where a task's time went: {start, end, stretches: [{lane, from, to, cause}], totals: {lane: ms}, isGoing}.
    Times are in ms. Read from the task, its order's loaded activity, its questions and its held or delivered work. */
function taskTimeline(record, task, now = Date.now()) {
  const who = nameOf(task.persona);
  const start = givenAt(record, task);
  const ended = hasEnded(task) ? +toDate(task.endedAt) : null;
  // Work held for the King goes on waiting for him after the task ended, until he merged or kept it.
  const decided = task.delivery?.byKing ? +toDate(task.delivery.at) : null;
  const isHeld = task.status === "completed" && ended != null && (decided != null || !!mergeOf(task.id));
  const end = Math.max(start, ended == null ? now : isHeld ? (decided ?? now) : ended);
  const isGoing = ended == null || (isHeld && decided == null);

  const stretches = [];
  // A step of a plan waiting for others is in line from the start.
  let open = { lane: task.status === "waiting" ? "queued" : "working", from: start, cause: `MANTRI gave ${who} the task: ${task.summary}`, kind: "assigned" };
  /** From `at` on, the task's time is in `lane`. A testing step after another is a stretch of its own. */
  const turn = (lane, at, cause, kind) => {
    if (lane === open.lane && lane !== "testing") return;
    const from = Math.min(end, Math.max(start, at));
    if (from > open.from) stretches.push({ lane: open.lane, from: open.from, to: from, cause: open.cause });
    open = { lane, from: Math.max(open.from, from), cause, kind };
  };

  const lines = record.activity.filter((line) => line.delegationID === task.id || (!line.delegationID && line.lane));
  let isOver = false; // past the task's own end
  for (const line of lines) {
    const at = +toDate(line.at);
    if (at < start) continue;
    if (ended != null && (at > ended || line.kind === "finished")) {
      if (!isHeld || at >= end) break;
      if (!isOver) {
        isOver = true;
        turn("waiting", ended, `The work was held for your word on merging it`, "held");
      }
      if (line.lane && line.delegationID) turn(line.lane, at, shortLine(line.text), line.kind);
      continue;
    }
    const lane = laneOfLine(line, task, open);
    if (lane) turn(lane, at, causeOfLine(line, task), line.kind);
  }
  if (isHeld && !isOver) turn("waiting", ended, "The work was held for your word on merging it", "held");
  if (end > open.from) stretches.push({ lane: open.lane, from: open.from, to: end, cause: open.cause, isOpen: isGoing });

  const totals = Object.fromEntries(TIME_LANES.map(({ id }) => [id, 0]));
  for (const s of stretches) totals[s.lane] += s.to - s.from;
  return { start, end, stretches, totals, isGoing };
}

/** The lane a line of the task puts its time in from then on, or null when it leaves it where it was. */
function laneOfLine(line, task, open) {
  if (line.lane) return line.lane;
  switch (line.kind) {
    case "asked":
    case "interrupted":
      return "waiting";
    case "answered":
      return "working";
    // The King's words after an interruption set it to work again, also after the court's note, on taking
    // it up after a relaunch or a set-aside, that it still waits for them; while it works they change nothing.
    case "told":
      return open.kind === "interrupted" || (open.kind === "note" && open.lane === "waiting") ? "working" : null;
    case "said":
    case "tool":
    case "refused":
      // Its member's own lines are work, whatever came before them.
      return line.persona !== task.persona ? null : isTestingStep(line) ? "testing" : "working";
    default:
      return null;
  }
}

/** Why a stretch began, in a line: what the line that began it said. */
function causeOfLine(line, task) {
  const who = nameOf(task.persona);
  switch (line.kind) {
    case "asked":
      return `${who} asked you: ${shortLine(line.text)}`;
    case "interrupted":
      return "You interrupted the work";
    case "answered":
      return `You answered: ${shortLine(line.text)}`;
    case "told":
      return `You told ${who}: ${shortLine(line.text)}`;
    case "said":
      return `${who} said: ${shortLine(line.text)}`;
    case "tool":
      return `${who} ran ${shortLine(line.text)}`;
    case "refused":
      return `A step was refused or failed: ${shortLine(line.text)}`;
    default:
      return shortLine(line.text);
  }
}

/* ---------- The Timeline tab ---------- */

/** "14:02 to 14:40": both ends of a stretch, with the day when it is not today. */
const fromTo = (from, to, isOpen) => `${at(new Date(from))} to ${isOpen ? "now" : at(new Date(to))}`;

/** One stretch's words: its lane, its ends, how long it lasted and why it began. */
const stretchWords = (lane, s) => `${lane.title}, ${fromTo(s.from, s.to, s.isOpen)} (${lasted(s.to - s.from)}). ${s.cause}`;

function timelineTab(record, task) {
  if (court.loadedOrderID !== record.order.id) return `<p class="note">Fetching what happened…</p>`;
  const line = taskTimeline(record, task);
  const span = line.end - line.start;
  if (span <= 0) return `<p class="note">No time has passed on it yet.</p>`;
  const place = (t) => ((t - line.start) / span) * 100;
  const lanes = TIME_LANES.map((lane) => {
    const mine = line.stretches.filter((s) => s.lane === lane.id);
    const marks = mine.map((s, i) => {
      const words = stretchWords(lane, s);
      return `<span class="stretch lane-${lane.id}${s.isOpen ? " is-open" : ""}" role="img" tabindex="${i === 0 ? 0 : -1}" data-key="stretch:${lane.id}:${i}" style="left:${place(s.from).toFixed(3)}%;width:${(place(s.to) - place(s.from)).toFixed(3)}%" aria-label="${escape(words)}" data-tip="${escape(words)}"></span>`;
    });
    const total = line.totals[lane.id];
    const said = total ? lasted(total) : "none";
    return `<li class="lane${total ? "" : " is-empty"}" data-lane="${lane.id}"><span class="lane-name" data-tip="${escape(lane.about)}">${escape(lane.title)}</span><span class="track" role="group" aria-label="${escape(`${lane.title}: ${plural(mine.length, "stretch", "stretches")}`)}">${marks.join("")}</span><span class="lane-total mono">${said}</span></li>`;
  });
  const ticks = [0, 0.25, 0.5, 0.75, 1].map((f) => {
    const t = line.start + span * f;
    return `<span class="tick" style="left:${(f * 100).toFixed(1)}%">${f === 1 && line.isGoing ? "now" : clock(new Date(t))}</span>`;
  });
  const whole = `${lasted(span)} in all, from ${escape(exactTime(new Date(line.start)))} ${line.isGoing ? "until now, and still going" : `to ${escape(exactTime(new Date(line.end)))}`}.`;
  return `<section class="timeline" aria-label="${escape(`Where the time of ${taskKey(task)} went`)}">
    <p class="label">Where its time went</p>
    <div class="clock" aria-hidden="true">${ticks.join("")}</div>
    <ol class="lanes">${lanes.join("")}</ol>
    <p class="note">${whole} Rest the pointer on a stretch for when it began and ended, and why.</p>
  </section>`;
}

/* ---------- The History tab ---------- */

/** Who did what a line of the task records, as the history names them: the King, or a member by name. */
function doerOfLine(line, task) {
  if (line.kind === "told" || line.kind === "interrupted") return "King";
  if (line.kind === "answered") return "King";
  if (line.kind === "steered") return "MANTRI";
  // The court's own notes on a member's task are written under that member; they are the court's words.
  if (line.kind === "note" && line.persona === task.persona) return "Court";
  return nameOf(line.persona);
}

/** What kind of thing a history line is, in a word. */
const HISTORY_KINDS = {
  given: "Given",
  said: "Reply",
  steered: "Word",
  told: "Word",
  asked: "Card",
  answered: "Decision",
  interrupted: "Decision",
  decided: "Decision",
  finished: "Report",
  refused: "Refused",
  ended: "Ended",
  note: "Note",
  steps: "Steps",
  withdrawn: "Card",
};

/** Every event of a task, oldest first: [{at, who, kind, html}]. */
function taskHistory(record, task) {
  const who = nameOf(task.persona);
  const given = givenAt(record, task);
  const events = [{ at: given, who: "MANTRI", kind: "given", html: `Gave ${escape(who)} the task: ${escape(task.summary)}` }];
  const ended = hasEnded(task) ? +toDate(task.endedAt) : Infinity;
  const decided = task.delivery?.byKing ? +toDate(task.delivery.at) : null;
  let steps = null; // the run of its member's steps being folded
  const answers = record.questions.filter((q) => q.delegationID === task.id && q.answer);
  for (const line of record.activity) {
    const isMine = line.delegationID === task.id;
    // The order's own lines that bear on the task: set aside, taken up again, stopped.
    const isOrders = !line.delegationID && line.kind === "note" && line.persona === "sarathi";
    if (!isMine && !(isOrders && +toDate(line.at) >= given && +toDate(line.at) <= ended)) continue;
    const at = +toDate(line.at);
    if (line.kind === "assigned") continue;
    // A step refused or failed goes with the run it ended; the task's own failure, after its end, stands alone.
    if (line.kind === "tool" || (line.kind === "refused" && steps && at <= ended)) {
      if (!steps) events.push((steps = { at, who, kind: "steps", count: 0, tests: 0 }));
      steps.count += 1;
      if (isTestingStep(line)) steps.tests += 1;
      continue;
    }
    steps = null;
    // The King's click on held work is told below, as his decision; the court's note of it goes with it.
    if (decided != null && line.kind === "note" && isMine && Math.abs(at - decided) < 2000) continue;
    let html = inline(line.text);
    if (line.kind === "asked") html = `Asked you: ${inline(line.text)}`;
    else if (line.kind === "interrupted") html = "Interrupted the work";
    else if (line.kind === "told" || line.kind === "steered") html = `Told ${escape(who)}: ${inline(line.text)}`;
    else if (line.kind === "finished") html = `Handed the work back${task.result ? `<details><summary class="label">The report</summary>${proseOrPlain(task.result, { folder: record.order.workspacePath })}</details>` : ""}`;
    let doer = doerOfLine(line, task);
    // An answer given by the folder's standing rule, not by the King's hand.
    if (line.kind === "answered" && answers.some((q) => q.answer.byItself && Math.abs(+toDate(q.answer.answeredAt) - at) < 2000)) doer = "By your rule";
    events.push({ at, who: doer, kind: line.kind === "refused" && at > ended ? "ended" : line.kind, html });
  }
  for (const q of record.questions) {
    if (q.delegationID !== task.id || q.status !== "withdrawn" || !q.endedAt) continue;
    events.push({ at: +toDate(q.endedAt), who: "Court", kind: "withdrawn", html: `Put away the card “${escape(q.title)}”${q.withdrawnBecause ? `: ${escape(q.withdrawnBecause)}` : ""}` });
  }
  if (decided != null) {
    const way = task.delivery.way === "merged" ? "Merged the work into the folder" : "Left the work out of the folder, kept on its branch";
    events.push({ at: decided, who: "King", kind: "decided", html: escape(way) });
  }
  for (const e of events) if (e.kind === "steps") e.html = `${plural(e.count, "step")} at work${e.tests ? `, ${e.tests} of them testing` : ""}`;
  return events.map((e, i) => ({ ...e, i })).sort((a, b) => a.at - b.at || a.i - b.i);
}

function historyTab(record, task) {
  if (court.loadedOrderID !== record.order.id) return `<p class="note">Fetching what happened…</p>`;
  const events = taskHistory(record, task).map((e) => {
    const date = new Date(e.at);
    const isKing = e.who === "King" || e.who === "By your rule";
    const more = e.kind === "steps" ? ` <button class="text-button" data-action="showTaskTab" data-value="activity" data-key="historySteps:${e.i}" aria-label="See its steps in the Activity tab">See them</button>` : "";
    return `<li class="event${isKing ? " by-king" : ""}" data-kind="${e.kind}"><time class="mono" datetime="${date.toISOString()}" data-tip="${escape(exactTime(date))}">${at(date)}</time><span class="doer">${escape(e.who)}</span><span class="what"><span class="event-kind">${HISTORY_KINDS[e.kind] || "Note"}</span> ${e.html}${more}</span></li>`;
  });
  return `<section class="history" aria-label="${escape(`Everything said and done on ${taskKey(task)}`)}">
    <p class="label">Everything said and done on it</p>
    <ol class="events">${events.join("")}</ol>
  </section>`;
}

/* ---------- Moving along a lane ---------- */

/** The arrow keys move from one stretch of a lane to the next; Tab moves between lanes. */
document.addEventListener("keydown", (event) => {
  const mark = event.target.closest?.(".timeline .stretch");
  if (!mark || event.metaKey || event.altKey || event.ctrlKey) return;
  const all = [...mark.parentElement.querySelectorAll(".stretch")];
  const at = all.indexOf(mark);
  const next = { ArrowRight: at + 1, ArrowLeft: at - 1, Home: 0, End: all.length - 1 }[event.key];
  if (next === undefined || !all[next]) return;
  event.preventDefault();
  event.stopPropagation();
  for (const s of all) s.tabIndex = s === all[next] ? 0 : -1;
  all[next].focus();
});
