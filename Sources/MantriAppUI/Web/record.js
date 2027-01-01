"use strict";
/* A task's record and what the King can do with a task.

   Behind "Open its work" a task has a record of its own, in eight tabs: Info,
   the facts of it (its key, who has it, how it stands and why it waits, the
   tool it ran on, when it was given and how long it took, its branch and
   what became of its files); Activity, its work step by step and what it
   handed back (thread.js draws that); Timeline, where its time went; and
   History, everything said and done on it (timeline.js draws those two); Cards, the cards it put before
   the King; Files, what its work changes, file by file and line by line; Session, what it is doing now,
   or its report once it has ended (taskpages.js draws those three); and Processes, what it has running
   and how much of the Mac each one takes, read again every few seconds while it is at work. Whatever a
   stopped task left running can be ended from there. Each task has a key the King can call it by, such
   as ALM-12, which the court gives it (Delegation.key).

   A task at work can be stopped, or closed as done before its member hands
   it back; one that failed or was stopped can be tried again. A row in the
   Orders panel, and a task under it, shows a summary of how it stands when
   the pointer rests on it or the keyboard's focus comes to it.

   Everything here is read from `court` (state.js) and `ui` (window.js).
   Loaded after window.js and tasks.js, so its actions join the rest. */

/* ---------- A task's key and how it stands ---------- */

/** The name the King knows a task by: its key, or for a task the court has not named, the start of its id. */
const taskKey = (task) => task.key || task.id.slice(0, 8);

/** Every task of every order the window knows of. */
const taskWithID = (id) => {
  for (const record of court.records) {
    const task = record.delegations.find((t) => t.id === id);
    if (task) return { record, task };
  }
  return null;
};

/** How a task stands, as its record, its row and its summary say it: {word, colour, look}. */
function taskStanding(record, task) {
  if (task.status === "waiting" && record.order.status === "running" && droppedWaits(task).length) return { word: "Needs your choice", colour: "violet", look: "ask" };
  const isLive = task.status === "running" && record.order.status === "running";
  if (isLive && stallOf(task.id)) return { word: "Gone quiet", colour: "red", look: "flag" };
  if (isLive && stuckOf(task.id)) return { word: "Held", colour: "red", look: "flag" };
  if (isLive && questionOf(task.id)) return { word: "Awaits your word", colour: "violet", look: "ask" };
  if (isLive && isInterruptedTask(task)) return taskState(task);
  if (isLive && taskWait(record, task)) return { word: "Waiting", colour: "cyan", look: "wait" };
  return taskState(task);
}

/** Why a task at work is not simply at work, if it is not: {words, since?, until?}. Worked out as the
    Orders panel works out an order's (tasks.js), for the one task. */
function taskWait(record, task) {
  if (task.status === "waiting" && record.order.status === "running") {
    const words = partWaitWords(task);
    return { words: droppedWaits(task).length ? `${words}: start it anyway, or drop it` : words };
  }
  if (task.status !== "running" || record.order.status !== "running") return null;
  const who = nameOf(task.persona);
  const stall = stallOf(task.id);
  if (stall) return { words: `${who} has gone quiet`, since: new Date(toDate(stall.flaggedAt) - stall.quietSeconds * 1000) };
  const asked = questionOf(task.id);
  if (asked) return { words: `Waits on your answer to its ${asked.kind === "plan" ? "plan" : "question"}`, since: toDate(asked.askedAt) };
  const signIn = signInWaitOf(task.id);
  if (signIn) return { words: `Needs a sign-in to ${toolName(signIn.backend)}`, since: toDate(signIn.since) };
  const stuck = stuckOf(task.id);
  if (stuck) {
    const tool = toolName(stuck.backend);
    if (stuck.triesAgainAt) return { words: `Held, tries ${tool} again`, until: toDate(stuck.triesAgainAt) };
    const why = isCrashLoop(stuck) ? "keeps crashing on" : stuck.why === "crashing" ? "ended abruptly on" : stuck.why === "lengthLimit" ? "cut off at the length limit of" : "keeps being refused by";
    return { words: `Held: ${who} ${why} ${tool}`, since: toDate(stuck.since) };
  }
  if (isInterruptedTask(task)) return { words: "Interrupted, waits for your word", since: toDate(task.interruptedAt) };
  const hold = toolHold(task.persona);
  if (hold?.kind === "signIn") return { words: `Needs a sign-in to ${hold.tool}` };
  if (hold?.kind === "allowance") return { words: `Waiting for ${hold.tool} allowance`, until: hold.until };
  const state = personaState(task.persona);
  if (state.status === "waiting") return { words: "Trying again after an error", since: toDate(state.since) };
  return null;
}

/** "since 14:02" or "until 15:30", for a wait that says when. */
const waitTime = (wait) => (wait?.until ? `until ${at(wait.until)}` : wait?.since ? `since ${at(wait.since)}` : "");

/** The tools a task ran on, in the order it ran on them, with the model where one was chosen, and why it
    moved if the court moved it. Before anything was recorded, the tool its member is set to now. */
function taskTools(record, task) {
  const uses = (record.toolUses || []).filter((u) => u.delegationID === task.id);
  if (!uses.length) {
    if (task.status !== "running") return { tools: "", switches: [] };
    return { tools: toolName(toolIDOf(task.persona)), switches: [], isGuess: true };
  }
  const tools = [];
  const switches = [];
  for (const use of uses) {
    const tool = toolName(use.backend) + (use.model ? ` (${use.model})` : "");
    if (!tools.includes(tool)) tools.push(tool);
    if (use.switchedFrom && use.switchReason) {
      const from = toolName(use.switchedFrom);
      const to = toolName(use.backend);
      const said =
        use.switchReason === "limit"
          ? `${from} reached its limit, so it went on on ${to}.`
          : use.switchReason === "keptFailing"
            ? `${from} kept failing, so it went on on ${to}.`
            : use.switchReason === "notOnThisComputer"
              ? `${from} cannot be relied on to confine commands on this PC, so it went on on ${to}.`
              : `No ${from} account was signed in, so it went on on ${to}.`;
      if (!switches.includes(said)) switches.push(said);
    }
  }
  return { tools: tools.join(", then "), switches };
}

/** How long a task took, or has taken so far. */
function taskTook(task) {
  const start = toDate(task.startedAt);
  if (task.status === "running") return running(start);
  const end = toDate(task.endedAt);
  return end ? elapsed(+start + (Date.now() - end)) : "";
}

/* ---------- What the King can do with a task ---------- */

/** The buttons for what can be done with a task now: stop it or close it as done while it is at work;
    try it again once it failed or was stopped. An order that has ended is asked, through MANTRI, to give
    the task out again, as a follow-up. `small` draws them small, as on a task's fold in the card. */
function taskActionButtons(record, task, { small = true } = {}) {
  const size = small ? " small" : "";
  const who = nameOf(task.persona);
  const named = `${who}, ${taskKey(task)}, ${task.summary}`;
  const buttons = [];
  if (task.status === "running" && record.order.status === "running") {
    buttons.push(
      button("askToCloseTask", task.id, "Finish it now…", {
        look: `button${size}`,
        name: `Finish it now: ${named}`,
        tip: "End it now and bring in what it has written, as if it had handed the work back",
      }),
      button("stopTask", task.id, "Stop task", { look: `button${size} bad`, name: `Stop task: ${named}` }),
    );
  } else if (task.status === "waiting" && record.order.status === "running") {
    const isStuck = droppedWaits(task).length > 0;
    buttons.push(
      button("startWaitingTask", task.id, isStuck ? "Start anyway" : "Start now", {
        look: `button${size}`,
        name: `${isStuck ? "Start anyway" : "Start now"}: ${named}`,
        tip: "Start it from the folder as it is, without waiting for what it waits for to be merged",
      }),
      button("stopTask", task.id, "Drop it", { look: `button${size} bad`, name: `Drop it before it starts: ${named}`, tip: "The steps that wait for it ask you too" }),
    );
  } else if (task.status === "failed" || task.status === "stopped") {
    const word = task.status === "failed" ? "Try again" : "Start again";
    const isOrderOn = record.order.status === "running";
    buttons.push(
      button(isOrderOn ? "retryTask" : "askAgain", task.id, word, {
        look: `button${size}`,
        name: `${word}: ${named}`,
        tip: isOrderOn ? `${who} takes it up again in the folder it worked in` : "The order has ended, so MANTRI is asked, as a follow-up, to give it out again",
      }),
    );
  }
  return buttons.join("");
}

/** What the King says when an ended order's task is to be given out again, as a follow-up to its order. */
function againWords(task) {
  const how = task.status === "failed" ? "did not finish" : "was stopped before it finished";
  return `Give ${nameOf(task.persona)}'s task ${taskKey(task)} out again: “${task.summary}”. It ${how}.`;
}

/* ---------- The task's record ---------- */

/** The record's tabs, in the order they stand. */
const TASK_TABS = [
  { id: "info", title: "Info" },
  { id: "activity", title: "Activity" },
  { id: "timeline", title: "Timeline" },
  { id: "history", title: "History" },
  { id: "cards", title: "Cards" },
  { id: "files", title: "Files" },
  { id: "session", title: "Session" },
  { id: "processes", title: "Processes" },
];
/** Which tab a task's record opens on, until the King picks another. */
const FIRST_TASK_TAB = "activity";
const taskTab = () => (TASK_TABS.some((t) => t.id === ui.taskTab) ? ui.taskTab : FIRST_TASK_TAB);

/** The whole record: its head, its tabs, the tab on show and what can be done with the task. `activity`
    is the Activity tab's HTML, which thread.js makes. */
function taskRecord(record, task, activity) {
  const who = nameOf(task.persona);
  const standing = taskStanding(record, task);
  const isLive = task.status === "running" && record.order.status === "running";
  const shown = taskTab();
  if (shown !== "files") forgetChangesSoFar(task.id);
  const tabs = TASK_TABS.map(({ id, title }) => {
    const isShown = id === shown;
    return `<button class="tab" role="tab" id="task-tab-${id}" data-action="showTaskTab" data-value="${id}" data-key="showTaskTab:${id}" aria-selected="${isShown}" aria-controls="task-panel" tabindex="${isShown ? 0 : -1}">${title}</button>`;
  }).join("");
  const panel =
    {
      info: () => taskInfo(record, task),
      timeline: () => timelineTab(record, task),
      history: () => historyTab(record, task),
      cards: () => cardsTab(record, task),
      files: () => filesTab(record, task),
      session: () => sessionTab(record, task),
      processes: () => taskProcessesPanel(task),
    }[shown]?.() ?? activity;
  const actions = taskActionButtons(record, task);
  // Interrupt its turn, or let an interrupted one carry on (thread.js); not while it waits on the King's answer or a sign-in.
  const control = !isLive || signInWaitOf(task.id) || stuckOf(task.id) ? "" : task.interruptedAt ? carryOnButton(task) : questionOf(task.id) ? "" : interruptButton(task);
  return `<section class="session task-record" aria-label="${escape(`${who}'s task ${taskKey(task)}`)}">
    <div class="session-top">${button("closeTask", "", `${ICONS.back}<span>The order</span>`, { look: "text-button back", name: "Back to the order" })}<span class="emblem ${standing.colour}">${emblem(task.persona, 0.1)}</span><b>${escape(who)}</b><span class="key mono">${escape(taskKey(task))}</span><span class="clip">${escape(task.summary)}</span><span class="spacer"></span>${control}<span class="mono ${standing.colour}">${standing.word.toLowerCase()} ${isLive ? running(toDate(task.interruptedAt || task.startedAt)) : ""}</span></div>
    <div class="task-tabs" role="tablist" aria-label="${escape(`The record of ${taskKey(task)}`)}">${tabs}</div>
    <div class="task-panel" id="task-panel" role="tabpanel" aria-labelledby="task-tab-${shown}">${panel}</div>
    ${actions ? `<div class="actions task-actions">${actions}</div>` : ""}</section>`;
}

/** The Info tab: the facts of a task, one to a line. */
function taskInfo(record, task) {
  const who = nameOf(task.persona);
  const standing = taskStanding(record, task);
  const wait = taskWait(record, task);
  const started = toDate(task.startedAt);
  const ended = toDate(task.endedAt);
  const row = (name, html) => (html ? `<dt>${name}</dt><dd>${html}</dd>` : "");
  const { tools, switches, isGuess } = taskTools(record, task);
  const toolWords = tools && `${escape(tools)}${isGuess ? ' <span class="mute">· its member\'s tool now</span>' : ""}${switches.map((s) => `<br><span class="note">${escape(s)}</span>`).join("")}`;
  const merge = mergeOf(task.id);
  const isKept = court.keptWorktrees.some((k) => k.delegationID === task.id);
  const files = merge
    ? `${merge.problem ? "Could not be merged; review it" : "Waits for you to merge it"} ${button("openMerge", task.id, "Review", { look: "button small main", name: `Review the work to merge: ${task.summary}` })}`
    : task.outcome
      ? `${escape(task.outcome)}${isKept ? ` ${button("openPage", "kept", "Kept folders", { look: "button small" })}` : ""}`
      : "";
  const order = button("closeTask", "", escape(record.order.text), { look: "link-button", name: `Its order: ${record.order.text}. Back to it` });
  return `<dl class="facts">
    ${row("Key", `<span class="mono">${escape(taskKey(task))}</span>`)}
    ${row("Task", escape(task.summary))}
    ${row("Member", `${escape(who)} <span class="mute">· ${escape(member(task.persona).title)}</span>`)}
    ${row("Status", `${lookMark(standing.look, standing.colour)} ${escape(standing.word)}`)}
    ${row("Waiting", wait && `${escape(wait.words)}${waitTime(wait) ? ` <span class="mute">· ${waitTime(wait)}</span>` : ""}`)}
    ${row("Order", order)}
    ${row("Tool", toolWords)}
    ${row("Given", escape(exactTime(started)))}
    ${row("Ended", ended && escape(exactTime(ended)))}
    ${row(task.status === "running" ? "For" : "Took", taskTook(task))}
    ${row("Branch", task.branch && `<span class="mono">${escape(task.branch)}</span>`)}
    ${row("Files", files)}
    ${row("Id", `<span class="mono">${escape(task.id)}</span>`)}
  </dl>
  <details data-opens="brief:${escape(task.id)}" ${ui.opened[`brief:${task.id}`] ? "open" : ""}><summary class="label" data-key="brief:${escape(task.id)}">The brief</summary><p class="note brief">${escape(task.brief)}</p></details>`;
}

/* ---------- The Processes tab ---------- */

/** How often a task's processes are read again while it is at work and the tab is shown. */
const PROCESSES_EVERY = 5000;
/** Tasks whose processes have been asked for and not yet told. */
const processesAsked = new Set();

/** Asks the court what a task has running. */
function askForProcesses(taskID) {
  if (processesAsked.has(taskID)) return;
  processesAsked.add(taskID);
  send({ readTaskProcesses: { delegationID: taskID } });
}

/** The task whose record shows its Processes tab now, if one does. */
function processesShown() {
  if (taskTab() !== "processes" || !ui.card || !ui.cardTask) return null;
  return taskOf(ui.cardTask);
}

/** "12.5%", "0%": of one processor core. */
const cpuWords = (percent) => `${percent >= 10 || percent === 0 ? Math.round(percent) : percent.toFixed(1)}%`;

/** The Processes tab: what the task has running, and how much each one takes. */
function taskProcessesPanel(task) {
  const who = nameOf(task.persona);
  const read = court.taskProcesses[task.id];
  if (!read) {
    queueMicrotask(() => askForProcesses(task.id));
    return `<p class="note processes-note">Reading what ${escape(who)}'s task has running…</p>`;
  }
  const again = button("readTaskProcesses", task.id, processesAsked.has(task.id) ? "Reading…" : "Read again", {
    look: "button small",
    name: "Read the task's processes again",
    more: processesAsked.has(task.id) ? "disabled" : "",
  });
  const when = clockWithSeconds(toDate(read.readAt));
  const left = !read.isAtWork && read.processes.length > 0;
  let head;
  if (read.isAtWork) head = `${plural(read.processes.length, "process", "processes")} running for this task, read at ${when}. Read again every few seconds while it is at work.`;
  else if (left) head = `The task is not at work, but ${read.processes.length === 1 ? "this process it started is" : "these processes it started are"} still running, as of ${when}.`;
  else head = `Nothing this task started is running, as of ${when}.`;
  const rows = read.processes
    .map((p) => {
      const command = p.command || "(could not be read)";
      const shown = command.length > 160 ? `${command.slice(0, 159)}…` : command;
      const session = p.isSession ? ` <span class="mute">· ${escape(who)}'s session</span>` : "";
      return `<tr><td class="command" title="${escape(command)}"><span class="mono">${escape(shown)}</span>${session}</td><td class="num mono">${p.pid}</td><td class="num mono">${cpuWords(p.cpuPercent)}</td><td class="num mono">${sizeWords(p.memoryBytes)}</td></tr>`;
    })
    .join("");
  const table = rows
    ? `<table class="processes"><thead><tr><th scope="col">Command</th><th scope="col" class="num">Id</th><th scope="col" class="num" title="Share of one processor core">CPU</th><th scope="col" class="num">Memory</th></tr></thead><tbody>${rows}</tbody></table>`
    : "";
  const end = left
    ? button("endTaskProcesses", task.id, read.processes.length === 1 ? "End it" : "End them", {
        look: "button small bad",
        name: `End ${plural(read.processes.length, "process", "processes")} the task left running`,
      })
    : "";
  const problem = read.problem ? `<p class="note warn">${escape(read.problem)}</p>` : "";
  return `<div class="processes-head"><p class="note">${escape(head)}</p><span class="spacer"></span>${end}${again}</div>${problem}${table}`;
}

// While a task at work shows its Processes tab, it is read again every few seconds.
setInterval(() => {
  if (document.hidden) return;
  const task = processesShown();
  const read = task && court.taskProcesses[task.id];
  if (read?.isAtWork && Date.now() - toDate(read.readAt) >= PROCESSES_EVERY) askForProcesses(task.id);
}, 1000);

/* ---------- A row's summary in the Orders panel ---------- */

/** What a row in the Orders panel shows when the pointer rests on it, or the keyboard's focus comes to it:
    how its order stands, why it waits, when it was given, and each of its tasks; for a task's chip, the
    task's own facts. Read out as the row's description too. */
function rowFactsHTML(anchor) {
  const [action, value] = [anchor.dataset.action, anchor.dataset.value];
  if (action === "openTask") {
    const found = taskWithID(value.split("|")[1]);
    return found && taskFacts(found.record, found.task);
  }
  const record = recordOf(value);
  return record && orderFacts(record);
}

const factRow = (name, html, isStrong) => (html ? `<dt>${name}</dt><dd class="${isStrong ? "strong" : ""}">${html}</dd>` : "");

function orderFacts(record) {
  const { order } = record;
  const group = groupOf(record);
  const state = orderState(record);
  const wait = reasonOf(record, group);
  const created = toDate(order.createdAt);
  const tasks = record.delegations.map((task) => {
    const standing = taskStanding(record, task);
    const { tools } = taskTools(record, task);
    return `<li>${lookMark(standing.look, standing.colour)}<span class="mono">${escape(taskKey(task))}</span> <b>${escape(nameOf(task.persona))}</b> <span class="clip">${escape(task.summary)}</span><span class="mute">${escape(standing.word.toLowerCase())}${tools ? ` · ${escape(tools)}` : ""}</span></li>`;
  });
  const merges = court.waitingMerges.filter((m) => m.orderID === order.id).length;
  const time = order.status === "running" ? running(created) : "";
  return `<h3>${orderMark(record)}<span>${escape(state.word)} ${time}</span></h3>
    <dl>${factRow("Order", escape(order.text), true)}${factRow("Waiting", wait && `${escape(wait.words)}${waitTime(wait) ? ` · ${waitTime(wait)}` : ""}`)}${factRow("Given", escape(exactTime(created)))}${factRow("Ended", order.endedAt && escape(exactTime(toDate(order.endedAt))))}${factRow("Merge", merges && plural(merges, "piece of work waits", "pieces of work wait") + " for you")}</dl>
    ${tasks.length ? `<hr><p class="label">${plural(tasks.length, "task")}</p><ul class="fact-tasks">${tasks.join("")}</ul>` : ""}`;
}

function taskFacts(record, task) {
  const standing = taskStanding(record, task);
  const wait = taskWait(record, task);
  const { tools } = taskTools(record, task);
  const isLive = task.status === "running" && record.order.status === "running";
  const now = isLive ? `<span class="mono">${escapeCommand(currentStep(record, task))}</span>` : "";
  return `<h3><span class="mono">${escape(taskKey(task))}</span>${lookMark(standing.look, standing.colour)}<span>${escape(standing.word)} ${isLive ? running(toDate(task.startedAt)) : ""}</span></h3>
    <dl>${factRow("Task", escape(task.summary), true)}${factRow("Member", escape(nameOf(task.persona)))}${factRow("Waiting", wait && `${escape(wait.words)}${waitTime(wait) ? ` · ${waitTime(wait)}` : ""}`)}${factRow("Now", now)}${factRow("Tool", escape(tools))}${factRow("Branch", task.branch && `<span class="mono">${escape(task.branch)}</span>`)}</dl>`;
}

/** The summary: one box, shown beside the row it is for. Its words are the row's description, so a screen
    reader hears them with the row's name; the box itself is a picture of them, and is not read twice. */
const RowFacts = (() => {
  const SHOW_AFTER = 350; // ms a pointer rests on a row first
  let el = null;
  let anchorKey = null; // the data-key of the row it is for
  let waiting = 0;
  let isShown = false;

  function box() {
    if (!el) {
      el = document.createElement("div");
      el.id = "row-facts";
      el.className = "row-facts";
      el.setAttribute("aria-hidden", "true");
      el.hidden = true;
      $("#app").append(el);
    }
    return el;
  }
  const anchor = () => anchorKey && withKey(anchorKey, $("#orders"));
  const isRow = (target) => target?.closest?.("#orders .row[data-action=openCard], #orders .task-chip[data-action=openTask]");

  /** Fills the box for a row. It stays hidden unless `show`; the words are there for the description all the same. */
  function fill(target, show) {
    const html = rowFactsHTML(target);
    if (!html) return hide();
    anchorKey = target.dataset.key;
    const b = box();
    if (b.drawnHTML !== html) {
      b.innerHTML = html;
      b.drawnHTML = html;
      tick(b);
    }
    if (show) {
      b.hidden = false;
      isShown = true;
      place(target);
    }
  }

  function hide() {
    clearTimeout(waiting);
    if (!isShown && !anchorKey) return false;
    const wasShown = isShown;
    isShown = false;
    anchorKey = null;
    box().hidden = true;
    return wasShown;
  }

  /** To the left of the panel, level with the row, and always inside the window. */
  function place(target) {
    const app = $("#app").getBoundingClientRect();
    const at = target.getBoundingClientRect();
    const b = box();
    const GAP = 10;
    const width = b.offsetWidth;
    const height = b.offsetHeight;
    const beside = at.left - app.left - GAP - width;
    const left = beside >= 8 ? beside : Math.max(8, Math.min(app.width - width - 8, at.left - app.left));
    const top = Math.max(8, Math.min(app.height - height - 8, at.top - app.top - 6));
    b.style.transform = `translate(${Math.round(left)}px,${Math.round(top)}px)`;
  }

  document.addEventListener("pointerover", ({ target }) => {
    if (target.closest?.("#row-facts")) return clearTimeout(waiting);
    const row = isRow(target);
    clearTimeout(waiting);
    if (row && row.dataset.key === anchorKey && isShown) return;
    if (row) waiting = setTimeout(() => fill(row, true), isShown ? 0 : SHOW_AFTER);
    else if (isShown && anchor() !== document.activeElement) waiting = setTimeout(hide, 150);
  });
  document.documentElement.addEventListener("pointerleave", () => anchor() !== document.activeElement && hide());
  document.addEventListener("pointerdown", ({ target }) => !target.closest?.("#row-facts") && hide());
  document.addEventListener("focusin", ({ target }) => {
    const row = isRow(target);
    if (row === target) fill(row, usesKeys);
    else if (anchorKey) hide();
  });
  document.addEventListener("focusout", ({ target, relatedTarget }) => {
    if (target.dataset?.key === anchorKey && !isRow(relatedTarget)) hide();
  });
  // Escape puts the summary away first, before anything else it would close.
  document.addEventListener(
    "keydown",
    (event) => {
      if (event.key !== "Escape" || !isShown) return;
      event.preventDefault();
      event.stopPropagation();
      isShown = false;
      box().hidden = true;
    },
    true,
  );

  // The panel is drawn again as the court moves: the summary follows its row there, with what is true now.
  new MutationObserver(() => {
    if (!anchorKey) return;
    const row = anchor();
    if (!row || !row.checkVisibility() || row.closest("[inert]")) return hide();
    fill(row, isShown);
  }).observe($("#orders"), { childList: true, subtree: true });

  return { hide, get isShown() { return isShown; } };
})();

/* ---------- What its buttons and keys do ---------- */

Object.assign(ACTIONS, {
  showTaskTab(id) {
    ui.taskTab = id;
    // Read afresh each time the tab is shown.
    const task = processesShown();
    if (task) askForProcesses(task.id);
  },
  readTaskProcesses(taskID) {
    askForProcesses(taskID);
  },
  endTaskProcesses(taskID) {
    const read = court.taskProcesses[taskID];
    if (!read || read.isAtWork || !read.processes.length) return;
    processesAsked.add(taskID);
    send({ endTaskProcesses: { delegationID: taskID } });
    toast(`Ending ${plural(read.processes.length, "process", "processes")}`);
  },
  askToCloseTask(delegationID) {
    ui.dialog = { kind: "closeTask", id: delegationID };
  },
  startWaitingTask(delegationID) {
    send({ startWaitingTask: { delegationID } });
    const found = taskWithID(delegationID);
    if (found) toast(`Starting ${taskKey(found.task)}`);
  },
  retryTask(delegationID) {
    send({ retryTask: { delegationID } });
    const found = taskWithID(delegationID);
    if (found) toast(`${found.task.status === "failed" ? "Trying" : "Starting"} ${taskKey(found.task)} again`);
  },
  askAgain(delegationID) {
    const found = taskWithID(delegationID);
    if (!found) return;
    const text = againWords(found.task);
    send({ followUp: { orderID: found.record.order.id, text } });
    echo(text, found.record, { kind: "followUp" });
    toast("Asked MANTRI to give it out again");
  },
});

/** The words of the dialog that asks before a task is closed as done (settings.js draws it). */
function closeTaskWords(id) {
  const found = taskWithID(id);
  const who = found ? nameOf(found.task.persona) : "Its member";
  const key = found ? taskKey(found.task) : "the task";
  return {
    title: `Finish ${escape(key)} now?`,
    text: `${who} stops now, before handing the work back. What it has written so far is brought into your folder as it stands, as if it had finished, and MANTRI is told you closed it.`,
    yes: "Finish it now",
  };
}

/** Arrow keys, Home and End move between the record's tabs, and show the one they reach. */
document.addEventListener("keydown", (event) => {
  const tab = event.target.closest?.(".task-tabs [role=tab]");
  if (!tab || event.metaKey || event.altKey || event.ctrlKey) return;
  const ids = TASK_TABS.map((t) => t.id);
  const at = ids.indexOf(tab.dataset.value);
  const next = { ArrowRight: at + 1, ArrowLeft: at - 1, Home: 0, End: ids.length - 1 }[event.key];
  if (next === undefined) return;
  event.preventDefault();
  event.stopPropagation();
  ui.taskTab = ids[(next + ids.length) % ids.length];
  draw();
  withKey(`showTaskTab:${ui.taskTab}`)?.focus();
});
