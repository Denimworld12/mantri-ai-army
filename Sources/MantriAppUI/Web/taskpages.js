"use strict";
/* Three more tabs of a task's record (record.js): its Cards, its Files and
   its Session.

   Cards: every card the task put before the King, oldest first: each
   question and plan with the answer it got, each GitHub step it asked for
   in this launch with what became of it, and its Merge card. Each opens
   in place, to be read and not answered; one still waiting has a way to
   the card where it is answered.

   Files: each file its work changes, with its lines added and removed, and
   the change itself, line by line, for any of them. While the task works,
   what it has written in its own copy so far; once its work is held,
   merged or kept, what its commits change. The court reads them when the
   tab is shown (`readTaskChanges`); git only reads.

   Session: the task's session as it stands. While it works: what it is
   doing now, its newest words and steps, and what it is writing; once it
   has ended, its report in full. Activity keeps every step.

   Loaded after record.js and timeline.js, whose tabs these join. */

/* ---------- Cards ---------- */

/** What became of a GitHub step, in a few words. */
const STEP_ENDS = {
  waiting: "Waits for your word",
  running: "Running now",
  done: "Ran",
  failed: "Ran, and did not succeed",
  declined: "Not run, at your word",
  withdrawn: "Not run: the task ended first",
};

/** Every card a task put before the King, oldest first: {id, pill, kind, title, answer, at, isOpen, body, go}. */
function taskCards(record, task) {
  const cards = (record.questions || [])
    .filter((q) => q.delegationID === task.id)
    .map((q) => ({
      id: `ask:${q.id}`,
      pill: kindWord(q),
      kind: "decision",
      title: q.title,
      answer: q.status === "open" ? "Awaits your word" : q.status === "answered" && q.answer ? answerLine(q) : `Not answered: ${q.withdrawnBecause || "withdrawn."}`,
      at: toDate(q.askedAt),
      isOpen: q.status === "open",
      body: () => pastDecision(q),
      go: q.status === "open" ? button("openWaiting", `task:${q.delegationID}`, "Answer it on its card", { look: "button small main", name: `Answer it on its card: ${q.title}` }) : "",
    }));
  for (const step of actionsOfTask(task.id)) {
    cards.push({
      id: `step:${step.id}`,
      pill: "GitHub",
      kind: "step",
      title: step.summary,
      answer: STEP_ENDS[step.status] || step.status,
      at: toDate(step.createdAt),
      isOpen: step.status === "waiting",
      body: () => githubStepRead(step),
      go: step.status === "waiting" ? button("openCard", step.orderID, "Answer it on its card", { look: "button small main", name: `Answer it on its card: ${step.summary}` }) : "",
    });
  }
  const merge = mergeOf(task.id);
  if (merge || task.delivery) {
    cards.push({
      id: `merge:${task.id}`,
      pill: "Merge",
      kind: "merge",
      title: task.summary,
      answer: merge ? (merge.problem ? "Could not be merged; waits for your word" : "Waits for your word") : deliveryWords(task),
      at: toDate(merge ? merge.createdAt : task.delivery.at),
      isOpen: !!merge,
      body: () => mergeRead(task, merge),
      go: merge
        ? button("openMerge", task.id, "Review it on its card", { look: "button small main", name: `Review the work to merge: ${task.summary}` })
        : button("openDelivery", task.id, "What was delivered", { look: "button small", name: `What was delivered: ${task.summary}` }),
    });
  }
  return cards.sort((a, b) => a.at - b.at);
}

/** A GitHub step as it was asked for, to be read: what it does, the command, why, and how it went. */
function githubStepRead(step) {
  const result = step.result ? `<pre class="mono step-result">${escape(step.result)}</pre>` : "";
  return `<dl class="facts">
    <dt>Step</dt><dd>${escape(step.summary)}</dd>
    <dt>Command</dt><dd><span class="mono">${escape(step.command)}</span></dd>
    <dt>Why</dt><dd>${inline(step.reason)}</dd>
    <dt>Asked</dt><dd>${escape(exactTime(toDate(step.createdAt)))}</dd>
    <dt>Answer</dt><dd>${escape(STEP_ENDS[step.status] || step.status)}${step.ranByItself ? ` <span class="mute">· ${escape(step.ranBecause || "ran by itself")}</span>` : ""}</dd>
  </dl>${result}`;
}

/** A task's Merge card, to be read: what was asked, and the answer once there is one. */
function mergeRead(task, merge) {
  const files = merge ? merge.files : task.delivery.files;
  const said = merge ? (merge.problem ? `Could not be merged: ${escape(merge.problem)}` : "Waits for your word: merge it, or keep it on its branch.") : `${deliveryWords(task)}, ${escape(exactTime(toDate(task.delivery.at)))}.`;
  return `<p>${said}</p>${changedFiles(files, "What it changes", "No file is changed.")}`;
}

/** The Cards tab: one row to a card, each opening in place, to be read. */
function cardsTab(record, task) {
  const cards = taskCards(record, task);
  if (!cards.length) return `<p class="note task-empty">${escape(nameOf(task.persona))} has put no card before you for this task.</p>`;
  const rows = cards.map((c) => {
    const key = `taskcard:${c.id}`;
    const isShown = !!ui.opened[key];
    const body = isShown ? `<div class="task-card-read" role="group" aria-label="${escape(`${c.pill}: ${c.title}, to be read`)}"><p class="note read-only">${ICONS.clock}<span>As it was put to you. It can be read here, not answered.</span></p>${c.body()}${c.go ? `<div class="actions">${c.go}</div>` : ""}</div>` : "";
    return `<li class="task-card${c.isOpen ? " is-open" : ""}"><details data-opens="${escape(key)}" ${isShown ? "open" : ""}><summary data-key="${escape(key)}"><span class="kind for-${c.kind}">${escape(c.pill)}</span><span class="task-card-title"><b>${escape(c.title)}</b><span class="${c.isOpen ? "cyan" : "mute"}">${escape(c.answer)}</span></span><time class="mono">${escape(at(c.at))}</time></summary>${body}</details></li>`;
  });
  return `<p class="label">${plural(cards.length, "card")}</p><ul class="task-cards">${rows.join("")}</ul>`;
}

/* ---------- Files ---------- */

/** Where a task's changes are read from now: its copy while it works, its held work, or what was delivered. */
function changesSource(record, task) {
  if (task.status === "running" && record.order.status === "running") return "soFar";
  if (mergeOf(task.id)) return "held";
  if (task.delivery) return "delivered";
  return null;
}

/** The reading of a task's changes that is good for it now: the court's answer to an ask made while the task
    stood as it stands now, whatever the court found. One asked before the task moved on (it ended as it was
    read, say) is of what it was then, and is asked again. */
function taskChangesOf(record, task) {
  const read = court.taskChanges[task.id];
  return read && read.askedAs === changesSource(record, task) ? read : null;
}

/** Asks the court for what a task's work changes, as the window sees the task now (`source`), unless it is on its way. */
function readTaskChanges(id, source) {
  if (ui.askedTaskChanges.has(id)) return;
  ui.askedTaskChanges.set(id, source);
  send({ readTaskChanges: { delegationID: id } });
}

/** What a task at work has written is read again each time its Files tab is shown: it goes on writing. */
function forgetChangesSoFar(id) {
  const read = court.taskChanges[id];
  if (read?.source === "soFar" || read?.askedAs === "soFar") delete court.taskChanges[id];
}

/** The files a task's steps named as edited, for a task whose changes cannot be read: in the order first edited. */
function editedByItsSteps(record, task) {
  if (!holdsActivity(record)) return [];
  const lines = record.activity.filter((a) => a.delegationID === task.id && isEditLine(a));
  return [...new Set(lines.flatMap(editedPaths))];
}

/** One file of the list: its path and lines added and removed; opened, its change line by line. */
function fileRow(task, file, change, isUnread) {
  const key = `taskfile:${task.id}:${file.path}`;
  const isShown = !!ui.opened[key];
  const counts = file.added == null ? '<span class="mute">not counted in lines</span>' : lineCounts(file.added, file.removed);
  let body = "";
  if (isShown) {
    body = isUnread
      ? '<p class="note">Its change could not be read.</p>'
      : !change
      ? '<p class="note">Reading the change…</p>'
      : change.lines == null
        ? `<p class="note">${change.isBinary ? "Git does not show this file in lines." : "Too long to show here."}</p>`
        : change.lines === ""
          ? '<p class="note">No line changed: only how the file is kept.</p>'
          : `<pre class="diff" tabindex="0" role="region" aria-label="${escape(`Changes to ${file.path}`)}">${diffLines(change.lines)}</pre>`;
  }
  return `<li class="task-file"><details data-opens="${escape(key)}" ${isShown ? "open" : ""}><summary data-key="${escape(key)}" aria-label="${escape(`${file.path}: ${file.added == null ? "not counted in lines" : `${file.added} added, ${file.removed} removed`}. Open the change`)}"><span class="mono clip" data-tip="${escape(file.path)}">${escape(file.path)}</span><span class="spacer"></span><span class="mono">${counts}</span></summary>${body}</details></li>`;
}

/** The Files tab: each file the work changes, with its lines, and the change of any of them, line by line. */
function filesTab(record, task) {
  const source = changesSource(record, task);
  const who = escape(nameOf(task.persona));
  if (!source) {
    const named = editedByItsSteps(record, task);
    const isKept = court.keptWorktrees.some((k) => k.delegationID === task.id);
    const why =
      task.status === "waiting"
        ? `${who} has not started on it yet.`
        : !task.branch
          ? `${who} had no copy of the folder of its own, so there are no files of its own to show.`
          : `${who}'s work was not brought in, so there is no change to read here.`;
    const kept = isKept ? ` ${button("openPage", "kept", "Kept folders", { look: "button small" })}` : "";
    const list = named.length
      ? `<p class="label">${plural(named.length, "file")} its steps edited</p><ul class="task-files named">${named.map((p) => `<li class="task-file"><span class="mono clip" data-tip="${escape(p)}">${escape(p)}</span></li>`).join("")}</ul>`
      : "";
    return `<p class="note task-empty">${why}${task.outcome ? ` ${escape(task.outcome)}` : ""}${kept}</p>${list}`;
  }
  const read = taskChangesOf(record, task);
  if (!read) readTaskChanges(task.id, source);
  if (read?.source === "noCopy") return `<p class="note task-empty">${who} works without a copy of the folder of its own, so there are no files of its own to show.</p>`;
  const known = source === "held" ? mergeOf(task.id).files : source === "delivered" ? task.delivery.files : null;
  const files = read && !read.problem ? read.counts : known;
  const where =
    source === "soFar"
      ? `What ${who} has written in its own folder so far${read ? `, as of ${escape(clock(toDate(read.readAt)))}` : ""}`
      : source === "held"
        ? "Held for your word: what merging it would bring"
        : deliveryWords(task);
  const again = source === "soFar" ? button("readTaskChangesAgain", task.id, "Read again", { look: "text-button", name: "Read what it has written again" }) : "";
  const problem = read?.problem ? `<div class="fact bad">${ICONS.warning}<span>The changes could not be read: ${escape(read.problem)}</span></div>` : "";
  if (!files) {
    const waiting = read ? "" : '<p class="note">Reading the changes…</p>';
    return `<div class="files-head"><span class="label">${where}</span><span class="spacer"></span>${again}</div>${problem}${waiting}`;
  }
  const counted = files.filter((f) => f.added != null);
  const sum = (key) => counted.reduce((n, f) => n + f[key], 0);
  const changes = new Map((read?.files || []).map((f) => [f.path, f]));
  const whole = source === "held" ? ` All of it is on branch ${escape(mergeOf(task.id).branch)}.` : source === "delivered" ? ` All of it is in commit ${escape(task.delivery.commit)}.` : "";
  const cut = read?.isCut ? `<p class="note">Some of it is too long to show here.${whole}</p>` : "";
  const none = source === "soFar" ? `${who} has changed no file yet.` : "No file is changed.";
  const rows = files.map((f) => fileRow(task, f, read && !read.problem ? changes.get(f.path) : null, !!read?.problem)).join("");
  return `<div class="files-head"><span class="label">${where}</span><span class="spacer"></span>${again}</div>${problem}
    <p class="files-sum"><span class="mono">${plural(files.length, "file")} · ${lineCounts(sum("added"), sum("removed"))}</span></p>${cut}
    ${rows ? `<ul class="task-files">${rows}</ul>` : `<p class="note">${none}</p>`}`;
}

/* ---------- Session ---------- */

/** The Session tab: what the task is doing now while it works, and its report once it has ended. */
function sessionTab(record, task) {
  const who = escape(nameOf(task.persona));
  const isLive = isTellable(record, task);
  if (task.status === "waiting") {
    const wait = taskWait(record, task);
    return `<p class="note task-empty">${who} has not started yet${wait ? `: ${escape(wait.words)}` : ""}.</p>`;
  }
  if (isLive) {
    const wait = taskWait(record, task);
    const live = liveSteps(record, task);
    const writing = writingOf(record.order.id, task.id);
    const now = `<div class="session-now"><span class="label">Now</span> <span class="mono">${escapeCommand(currentStep(record, task))}</span>${wait ? `<p class="note">${escape(wait.words)}${waitTime(wait) ? ` · ${waitTime(wait)}` : ""}</p>` : ""}</div>`;
    const headsUp = live.headsUp ? `<div class="session-words"><span class="label">Its newest words</span><div class="prose">${inline(live.headsUp.text)}</div></div>` : "";
    const earlier = live.earlier ? `<p class="note">${plural(live.earlier, "earlier step")} ${button("showTaskTab", "activity", "on the Activity tab", { look: "text-button" })}</p>` : "";
    const steps = live.steps.length ? `<div class="session-steps"><span class="label">${live.isAfterWord ? "Its steps since your word" : "Its newest steps"}</span>${earlier}${liveStepList(live.steps)}</div>` : "";
    const written = writing ? `<div class="session-words is-writing"><span class="label">Writing now</span><div class="prose writing" aria-live="off">${markdown(writing)}</div></div>` : "";
    const loading = holdsActivity(record) ? "" : '<p class="note">Fetching what happened…</p>';
    return `${now}${loading}${headsUp}${steps}${written}<p class="note">${who} hands its report to MANTRI when it is done. It shows here then.</p>`;
  }
  const ended = toDate(task.endedAt);
  const how = { completed: "Handed back", failed: "Did not finish", stopped: "Stopped" }[task.status] || "Ended";
  const head = `<div class="session-now"><span class="label">${how}</span> <span class="mono">${ended ? escape(exactTime(ended)) : ""}${taskTook(task) ? ` · took ${escape(taskTook(task))}` : ""}</span></div>`;
  const report = task.result ? proseOrPlain(task.result, { folder: record.order.workspacePath }) : '<p class="note">Nothing was handed back.</p>';
  const outcome = task.outcome ? `<div class="fact">${ICONS.tray}<span>${escape(task.outcome)}</span></div>` : "";
  return `${head}<section class="session-report" aria-labelledby="session-report-title"><p class="label" id="session-report-title">Its report</p>${report}</section>${outcome}`;
}

/* ---------- What its buttons do ---------- */

// A card or a file is drawn whole only once it is opened: a change can be long. Opening one draws it.
document.addEventListener("toggle", ({ target }) => {
  if (/^task(card|file):/.test(target.dataset?.opens || "")) draw();
}, true);

Object.assign(ACTIONS, {
  readTaskChangesAgain(id) {
    const found = taskWithID(id);
    delete court.taskChanges[id];
    ui.askedTaskChanges.delete(id);
    if (found) readTaskChanges(id, changesSource(found.record, found.task));
  },
});
