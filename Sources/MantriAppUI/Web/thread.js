"use strict";
/* The thread beside an order's card, a task's own work behind "Open its work",
   and the reply box at the foot of the thread.

   What the King writes there goes where the card points: to a running task,
   straight into its session (tellTask), without waiting for MANTRI; or, on an
   order that has ended, to MANTRI as a follow-up order (followUp). Other tasks
   are never told. The last things the King wrote this way sit as chips above
   the order box (see `echoRow`). */

/** How many of the King's last exchanges are echoed above the order box. */
const ECHO_LIMIT = 2;
/** How many steps of a task's work are drawn; Activity has them all. */
const STEP_LIMIT = 200;

/* ---------- Orders that follow one another up ---------- */

/** Every order that follows up `orderID`, and those that follow them up, oldest first. */
function followUpsOf(orderID) {
  const found = [];
  const seen = new Set([orderID]);
  const walk = (id) => {
    for (const r of court.records) {
      if (r.order.followUpOf !== id || seen.has(r.order.id)) continue;
      seen.add(r.order.id);
      found.push(r);
      walk(r.order.id);
    }
  };
  walk(orderID);
  return found.sort((a, b) => a.order.createdAt - b.order.createdAt);
}

/** Whether the order `id` is `cardID` or follows it up, so that `cardID`'s thread shows it. */
function isInThreadOf(cardID, id) {
  const seen = new Set();
  for (let r = recordOf(id); r && !seen.has(r.order.id); r = recordOf(r.order.followUpOf)) {
    if (r.order.id === cardID) return true;
    seen.add(r.order.id);
    if (!r.order.followUpOf) break;
  }
  return false;
}

/* ---------- Where a reply goes ---------- */

const isTellable = (record, task) => task.status === "running" && record.order.status === "running";

/** What the reply box on the open card says and where what is written in it goes:
    {kind: "task", task, key, hint}, {kind: "followUp", orderID, key, hint}, or
    {kind: "none", words} when nothing can be told from here now. */
function replyTarget(record) {
  const task = ui.cardTask && record.delegations.find((t) => t.id === ui.cardTask);
  const tellTask = (t) => ({ kind: "task", task: t, key: `task:${t.id}`, hint: `Your command to ${nameOf(t.persona)}` });
  // A question waiting on the King is answered here, in the King's own words.
  const asking = (!task || questionOf(task.id)) && activeQuestion(record);
  if (asking) {
    const who = nameOf(asking.persona);
    const hint = asking.kind === "plan" ? `What should change in ${who}'s plan?` : `Answer ${who} in your own words`;
    return { kind: "answer", question: asking, key: `answer:${asking.id}`, hint };
  }
  if (task && isTellable(record, task)) return tellTask(task);
  // The thread goes on from its newest order.
  const latest = [record, ...followUpsOf(record.order.id)].at(-1);
  if (latest.order.status !== "running") {
    // When MANTRI's report ends on a question, the box answers that question.
    const hint = latest.report?.asks ? "Answer MANTRI in your own words" : "Add to this order";
    return { kind: "followUp", orderID: latest.order.id, key: `order:${latest.order.id}`, hint };
  }
  const atWork = latest.delegations.filter((t) => isTellable(latest, t));
  if (atWork.length === 1) return tellTask(atWork[0]);
  if (atWork.length > 1) return { kind: "none", words: `${atWork.length} tasks are at work. Open one's work to tell it something.` };
  if (isWaiting(latest)) return { kind: "none", words: "MANTRI takes this order up as soon as it is free. You can add to it once it reports." };
  return { kind: "none", words: "MANTRI is considering the order. Once it gives out work, you can tell each task from here." };
}

/** The King's own words, and where they went, as the chips above the order box show them. */
function echo(text, record, target) {
  const persona = target.kind === "task" ? target.task.persona : target.kind === "answer" ? target.question.persona : null;
  const taskID = target.kind === "task" ? target.task.id : target.kind === "answer" ? target.question.delegationID : null;
  ui.echoes = [...ui.echoes, { text, to: persona && nameOf(persona), orderID: record.order.id, taskID }].slice(-ECHO_LIMIT);
}

function sendReply() {
  const record = recordOf(ui.card);
  if (!record) return;
  const target = replyTarget(record);
  if (target.kind === "none") return;
  const text = (ui.replies[target.key] || "").trim();
  if (!text) return;
  ui.replies[target.key] = "";
  ui.replyError = null;
  ui.replyMoved = null;
  if (target.kind === "answer") {
    answerFromReply(target.question, text);
    // Nothing went if the answer could not be sent yet; the words stay in the box.
    if (ui.sentAnswers[target.question.id] === undefined) {
      ui.replies[target.key] = text;
      draw();
      return;
    }
    ui.sentAnswers[target.question.id] = text;
    echo(text, record, target);
    draw();
    $("#reply-text")?.focus({ preventScroll: true });
    return;
  }
  if (target.kind === "task") send({ tellTask: { delegationID: target.task.id, text } });
  else send({ followUp: { orderID: target.orderID, text } });
  echo(text, record, target);
  tell(target.kind === "task" ? `Sent to ${nameOf(target.task.persona)}.` : "Sent to MANTRI as a follow-up.");
  draw();
  $("#reply-text")?.focus({ preventScroll: true });
}

/** What the court refused of a reply goes back into the box it was written in. */
function replyRefused({ orderID, delegationID, text, reason }) {
  const key = delegationID ? `task:${delegationID}` : `order:${orderID}`;
  ui.replies[key] = ui.replies[key] ? `${text}\n${ui.replies[key]}` : text;
  const i = ui.echoes.findLastIndex((e) => e.text === text);
  if (i >= 0) ui.echoes.splice(i, 1);
  const record = recordOf(ui.card);
  if (record && replyTarget(record).key === key) ui.replyError = { key, reason };
  else addNotice(reason);
  tell(reason);
}

/* ---------- The thread ---------- */

/** About as many characters as fit in one line of the thread. */
const THREAD_WIDTH = 38;

/** One row: a small speaker label, the message and its time. A long message is cut short, with a way to open it. */
function threadRow(row) {
  const time = row.isWriting ? "writing" : row.at === Infinity ? running(row.since) : row.at ? clock(row.at) : "";
  let message = row.html;
  if (row.text != null) {
    const isLong = row.text.length > 5 * THREAD_WIDTH || row.text.split("\n").length > 5;
    const isOpen = !!ui.opened[row.id];
    const body = row.isMarkdown ? `<div class="prose">${markdown(row.text)}</div>` : `<p>${inline(row.text)}</p>`;
    message =
      (row.to ? `<span class="to mono">to ${escape(row.to)}</span>` : "") +
      `<div class="${isLong && !isOpen ? "cut" : ""}">${body}</div>` +
      (isLong ? button("toggleRow", row.id, isOpen ? "Show less" : "Show all", { look: "text-button", name: lineToggleName(isOpen, row.who, row.text) }) : "");
  }
  return `<div class="trow is-${row.kind}${row.isBad ? " bad" : ""}${row.isWriting ? " is-writing" : ""}" data-row="${escape(row.id)}"><span class="who mono">${escape(row.who)}</span><div class="msg">${message}</div><time class="mono">${time}</time></div>`;
}

/** Sorts rows by time, the live rows last, each kept in the order it was added when two share a time. */
function inOrder(rows) {
  return rows.map((row, i) => ({ ...row, i })).sort((a, b) => (a.at ?? 0) - (b.at ?? 0) || a.i - b.i);
}

/** What a task is doing now: its latest step, when its work is held, or its member's own line. */
function currentStep(record, task) {
  const line = holdsActivity(record) && record.activity.findLast((a) => a.delegationID === task.id && (a.kind === "tool" || a.kind === "said"));
  return line ? line.text.split("\n")[0] : personaState(task.persona).detail || task.summary;
}

const workingRow = (record, task) =>
  questionOf(task.id)
    ? {
        id: `working:${task.id}`,
        kind: "waits",
        who: "waiting",
        at: Infinity,
        since: toDate(questionOf(task.id).askedAt),
        html: `<p><b>${escape(nameOf(task.persona))}</b> · waits for your answer; the rest of the court works on</p>`,
      }
    : {
  id: `working:${task.id}`,
  kind: "working",
  who: "at work",
  at: Infinity,
  since: toDate(task.startedAt),
  html: `<p><b>${escape(nameOf(task.persona))}</b> · <span class="mono">${escapeCommand(currentStep(record, task))}</span></p>`,
      };

/** The reply a member is writing, as a live row of the thread: all of it so far, never cut short. */
const writingRow = (id, who, text) => ({
  id: `writing:${id}`,
  kind: "member",
  who,
  at: Infinity,
  isWriting: true,
  html: `<div class="prose writing" aria-live="off">${markdown(text)}</div>`,
});

/** What became of a task once it ended, as the thread says it. */
function taskEndRows(task) {
  if (task.status === "running") return [];
  const at = toDate(task.endedAt) || toDate(task.startedAt);
  const who = nameOf(task.persona);
  const rows =
    task.status === "completed"
      ? [{ id: `result:${task.id}`, kind: "member", who, at, text: task.result || "Handed the work back.", isMarkdown: true }]
      : [{ id: `ended:${task.id}`, kind: "app", who: "court", at, isBad: task.status === "failed", text: `${who} ${task.status === "failed" ? "did not finish" : "was stopped"}${task.result ? `: ${task.result}` : "."}` }];
  if (task.outcome) rows.push({ id: `outcome:${task.id}`, kind: "app", who: "court", at, text: task.outcome });
  return rows;
}

/** The thread of an order's card: the order, the work given out, what the King told the tasks,
    what came back, the report, and every follow-up after it, with a live row for work going on. */
function orderThread(record) {
  const rows = [];
  const earlier = recordOf(record.order.followUpOf);
  if (earlier) {
    rows.push({
      id: `earlier:${earlier.order.id}`,
      kind: "app",
      who: "court",
      at: toDate(record.order.createdAt),
      html: `<p>Follows up ${button("openCard", earlier.order.id, escape(earlier.order.text), { look: "link-button", name: `Follows up: ${earlier.order.text}. Open it` })}</p>`,
    });
  }
  for (const r of [record, ...followUpsOf(record.order.id)]) {
    const { order } = r;
    rows.push({ id: `order:${order.id}`, kind: "you", who: "King", at: toDate(order.createdAt), text: order.text });
    for (const task of r.delegations) {
      rows.push({
        id: `given:${task.id}`,
        kind: "app",
        who: "court",
        at: toDate(task.startedAt),
        html: `<p>MANTRI gave ${escape(nameOf(task.persona))} a task: ${escape(task.summary)}</p>${button("openTask", `${order.id}|${task.id}`, "Open its work", { look: "text-button", name: `Open its work: ${nameOf(task.persona)}, ${task.summary}` })}`,
      });
      rows.push(...taskEndRows(task));
    }
    rows.push(...questionRows(r));
    if (holdsActivity(r)) {
      for (const line of r.activity) {
        const task = line.delegationID && r.delegations.find((t) => t.id === line.delegationID);
        const at = toDate(line.at);
        if (line.kind === "told") rows.push({ id: line.id, kind: "you", who: "King", at, to: task && nameOf(task.persona), text: line.text });
        else if (line.kind === "steered") rows.push({ id: line.id, kind: "member", who: "MANTRI", at, to: nameOf(line.persona), text: line.text });
        else if (line.kind === "said" && line.persona === "mantri" && line.text.trim() !== (r.report?.text.trim() ?? "")) {
          rows.push({ id: line.id, kind: "member", who: "MANTRI", at, text: line.text });
        }
      }
    }
    const ended = toDate(order.endedAt);
    if (r.report) {
      rows.push(
        r === record
          ? { id: `report:${order.id}`, kind: "app", who: "court", at: toDate(r.report.createdAt), text: "MANTRI reported. The report is on this card." }
          : { id: `report:${order.id}`, kind: "member", who: "MANTRI", at: toDate(r.report.createdAt), text: r.report.text, isMarkdown: true },
      );
    } else if (order.status !== "running") {
      const why = order.failure || (order.status === "stopped" ? "Stopped by you." : "It ended without a report.");
      rows.push({ id: `end:${order.id}`, kind: "app", who: "court", at: ended, isBad: order.status === "failed", text: why });
    }
    if (order.status !== "running") continue;
    // MANTRI's reply as it is written, before the rows of work going on.
    const writing = isMantrisTurnOn(order) && writingOf(order.id);
    if (writing) rows.push(writingRow(order.id, "MANTRI", writing));
    const atWork = r.delegations.filter((t) => t.status === "running");
    for (const task of atWork) rows.push(workingRow(r, task));
    if (!atWork.length) {
      const { detail, since } = personaState("mantri");
      rows.push(
        isWaiting(r)
          ? { id: `waiting:${order.id}`, kind: "app", who: "court", at: Infinity, since: null, text: "Waiting for MANTRI, who hears one order at a time." }
          : { id: `working:${order.id}`, kind: "working", who: "at work", at: Infinity, since: toDate(since), html: `<p><b>MANTRI</b> · ${escape((isMantrisTurnOn(order) && detail) || "Has the order")}</p>` },
      );
    }
  }
  return inOrder(rows);
}

/** The thread of one task: its brief, what MANTRI and the King told it, what it said and handed back. */
function taskThread(record, task) {
  const who = nameOf(task.persona);
  const rows = [{ id: `brief:${task.id}`, kind: "member", who: "MANTRI", at: toDate(task.startedAt), to: who, text: task.brief }, ...questionRows(record, task.id)];
  if (court.loadedOrderID === record.order.id) {
    for (const line of record.activity) {
      if (line.delegationID !== task.id) continue;
      const at = toDate(line.at);
      if (line.kind === "told") rows.push({ id: line.id, kind: "you", who: "King", at, text: line.text });
      else if (line.kind === "steered") rows.push({ id: line.id, kind: "member", who: "MANTRI", at, text: line.text });
      else if (line.kind === "said") rows.push({ id: line.id, kind: "member", who, at, text: line.text });
    }
  }
  rows.push(...taskEndRows(task));
  const writing = task.status === "running" && writingOf(record.order.id, task.id);
  if (writing) rows.push(writingRow(task.id, who, writing));
  if (isTellable(record, task)) rows.push(workingRow(record, task));
  return inOrder(rows);
}

/* ---------- A task's own work ---------- */

/** The task's work as a short tree: each command with how it came back, what the member said, and its report. */
function sessionView(record, task) {
  const who = nameOf(task.persona);
  const stall = stallOf(task.id);
  const state = TASK_STATES[task.status];
  const asking = questionOf(task.id);
  const colour = stall ? "red" : asking ? "cyan" : state.colour;
  const isLoaded = court.loadedOrderID === record.order.id;
  const lines = isLoaded ? record.activity.filter((a) => a.delegationID === task.id && a.kind !== "assigned" && a.kind !== "finished") : [];
  const isLive = isTellable(record, task);
  const steps = [];
  lines.slice(-STEP_LIMIT).forEach((line, i, shown) => {
    const next = shown[i + 1];
    if (line.kind === "tool") {
      const branch = next?.kind === "refused" ? null : next ? "done" : isLive ? "running…" : "done";
      steps.push(`<li class="work-step is-tool"><span class="cmd mono">${escapeCommand(line.text)}</span>${branch ? ` <span class="branch mono">└ ${branch}</span>` : ""}</li>`);
    } else if (line.kind === "refused") {
      const after = shown[i - 1]?.kind === "tool";
      steps.push(`<li class="work-step is-refused"><span class="branch mono red">${after ? "└ " : ""}refused or failed</span> <span class="mono">${escapeCommand(line.text)}</span></li>`);
    } else if (line.kind === "said") {
      steps.push(`<li class="work-step is-said"><p>${inline(line.text)}</p></li>`);
    } else if (line.kind === "told" || line.kind === "steered" || line.kind === "answered") {
      steps.push(`<li class="work-step is-told"><span class="mono mute">${line.kind === "steered" ? "MANTRI" : "King"} ›</span> <span>${inline(line.text)}</span></li>`);
    } else if (line.kind === "asked") {
      steps.push(`<li class="work-step is-asked"><span class="mono cyan">asked the King ›</span> <span>${inline(line.text)}</span></li>`);
    } else {
      steps.push(`<li class="work-step is-note"><span>${inline(line.text)}</span></li>`);
    }
  });
  const writing = isLive && writingOf(record.order.id, task.id);
  if (writing) steps.push(`<li class="work-step is-said is-writing"><p>${inline(writing)}</p></li>`);
  const earlier = lines.length > STEP_LIMIT ? `<p class="note">${plural(lines.length - STEP_LIMIT, "earlier step")} are in Activity.</p>` : "";
  const nothing = isLoaded ? (isLive ? "Starting…" : "Nothing was recorded.") : "Fetching what happened…";
  const report = task.result
    ? `<div class="prose">${markdown(task.result)}</div>`
    : `<p class="note">${isLive ? `Working. ${escape(who)} hands its report to MANTRI when it is done.` : "Nothing was handed back."}</p>`;
  const flag = stall ? `<div class="fact bad">${ICONS.warning}<span>${escape(stallWords([stall]))}</span></div>` : "";
  const outcome = task.outcome ? `<div class="fact">${ICONS.tray}<span>${escape(task.outcome)}</span></div>` : "";
  return `<section class="session" aria-label="${escape(who)}'s work">
    <div class="session-top">${button("closeTask", "", `${ICONS.back}<span>The order</span>`, { look: "text-button back", name: "Back to the order" })}<span class="emblem ${colour}">${emblem(task.persona, 0.1)}</span><b>${escape(who)}</b><span class="clip">${escape(task.summary)}</span><span class="spacer"></span><span class="mono ${colour}">${stall ? "gone quiet" : asking ? "waiting on you" : state.word.toLowerCase()} ${isLive ? running(toDate(task.startedAt)) : ""}</span></div>
    ${flag}<p class="label">Its work</p>${earlier}<ol class="work-steps">${steps.join("") || `<li class="work-step is-note"><span>${nothing}</span></li>`}</ol>
    <div class="report-block"><span class="chip ${task.result ? "cyan" : "mute"}">${dot()}Report</span> ${report}</div>${outcome}
    <details data-opens="brief:${escape(task.id)}" ${ui.opened[`brief:${task.id}`] ? "open" : ""}><summary class="label" data-key="brief:${escape(task.id)}">The brief</summary><p class="note brief">${escape(task.brief)}</p></details>
    <p class="path">Task ${escape(task.id)}${task.branch ? `, on branch ${escape(task.branch)}` : ""}</p></section>`;
}

/* ---------- Drawing ---------- */

/** The thread column and its reply box. Called by drawCard once the card is in place. */
function drawThread(record) {
  const task = ui.cardTask && record.delegations.find((t) => t.id === ui.cardTask);
  const rows = task ? taskThread(record, task) : orderThread(record);
  const title = task ? `Proceedings · ${escape(nameOf(task.persona))}` : "Proceedings";
  put("#thread-head", `<span class="caps" id="thread-title">${title}</span>`);
  const log = $("#thread-rows");
  const isAtBottom = log.scrollTop + log.clientHeight >= log.scrollHeight - 24;
  const view = `${record.order.id}|${task?.id || ""}`;
  const isNewView = log.view !== view;
  put(log, rows.map(threadRow).join(""));
  // The thread follows what is said, unless the King has scrolled up to read.
  if (isNewView || isAtBottom) log.scrollTop = log.scrollHeight;
  log.view = view;
  drawReply(record);
}

/** Words written for a task of this card's thread that can no longer be told, such as a reply
    refused because its task had just handed its work back: [{key, to}], `to` naming the member. */
function strandedReplies(record, target) {
  const stranded = [];
  for (const r of [record, ...followUpsOf(record.order.id)]) {
    for (const t of r.delegations) {
      const key = `task:${t.id}`;
      if (key !== target.key && ui.replies[key]?.trim() && !isTellable(r, t)) stranded.push({ key, to: nameOf(t.persona) });
    }
  }
  return stranded;
}

/** The box is made once with the card, so what is typed in it and the focus stay; only what it says changes. */
function drawReply(record) {
  const target = replyTarget(record);
  // The King's words are never lost when the task they were written for ends, and never go to
  // another member. Only a follow-up takes them over, since MANTRI reads it and decides; until
  // the order can be followed up, they stay under their own task and the note keeps them in view.
  let stranded = strandedReplies(record, target);
  if (stranded.length && target.kind === "followUp") {
    const words = [...stranded.map(({ key }) => ui.replies[key]), ui.replies[target.key]].filter((w) => w?.trim());
    ui.replies[target.key] = words.join("\n");
    // Kept once, where they now are, so a restart neither loses them nor shows them twice (typing.js).
    for (const { key } of stranded) {
      delete ui.replies[key];
      keepDraft(REPLY_BOX + key, "");
    }
    keepDraft(REPLY_BOX + target.key, ui.replies[target.key]);
    if (stranded.some(({ key }) => key === ui.replyError?.key)) ui.replyError.key = target.key;
    // The King is told where the words went, until the King changes them or gives them.
    const to = [...new Set(stranded.map(({ to }) => to))].join(" and ");
    ui.replyMoved = { key: target.key, said: `What you wrote for ${to} is in the box. Give sends it to MANTRI as a follow-up.` };
    stranded = [];
  }
  const box = $("#card-reply");
  const text = $("#reply-text");
  const note = $("#reply-note");
  const error = $("#reply-error");
  const isNone = target.kind === "none";
  box.dataset.target = isNone ? "" : target.key;
  box.classList.toggle("is-none", isNone);
  const kept = stranded.map(({ key, to }) => `What you wrote for ${to} is kept until it can be given: “${ui.replies[key].trim()}”`);
  const moved = ui.replyMoved && ui.replyMoved.key === target.key ? ui.replyMoved.said : "";
  const said = [isNone ? target.words : "", moved, ...kept].filter(Boolean).join(" ");
  note.hidden = !said;
  if (note.textContent !== said) note.textContent = said;
  $("#reply-field").hidden = isNone;
  // A refusal is shown with the words it refused: those in the box, or else those kept in the note.
  const errorKey = !isNone && ui.replyError?.key === target.key ? target.key : stranded.find(({ key }) => key === ui.replyError?.key)?.key;
  const shownError = errorKey ? ui.replyError.reason : "";
  if (error.textContent !== shownError) error.textContent = shownError;
  error.hidden = !shownError;
  if (isNone) return;
  const draft = ui.replies[target.key] || "";
  if (text.value !== draft) text.value = draft;
  if (text.placeholder !== target.hint) {
    text.placeholder = target.hint;
    $("#reply-label").textContent =
      target.kind === "task"
        ? `${target.hint}. It goes straight to ${nameOf(target.task.persona)}, without waiting for MANTRI.`
        : target.kind === "answer"
          ? `${target.hint}. It goes straight to ${nameOf(target.question.persona)} as your answer.`
          : `${target.hint}. MANTRI takes it up as a follow-up.`;
  }
  text.style.height = "auto";
  text.style.height = `${Math.min(140, Math.max(36, text.scrollHeight))}px`;
  $("#reply-send").disabled = !draft.trim();
}

/** The parts of the card the thread needs, put in place with the card. */
const THREAD_PARTS = `<aside id="card-thread" aria-labelledby="thread-title"><header id="thread-head"></header>
  <div class="scroll" id="thread-rows" data-key="thread-rows" tabindex="0" role="log" aria-labelledby="thread-title"></div>
  <div id="card-reply"><p id="reply-note" class="note"></p><div id="reply-field"><label class="spoken" id="reply-label" for="reply-text">Add to this order</label><textarea id="reply-text" rows="1" data-key="reply-text"></textarea><button class="button small main" id="reply-send" data-key="reply-send" aria-label="Give (Return)">Give <kbd>⏎</kbd></button></div><p id="reply-error" class="red" role="alert" hidden></p></div></aside>`;

/** The chips above the order box: the King's last words on cards, each opening the card it was said on.
    A follow-up already shown as one of the `rounds` above the box (exchange.js) is not shown twice. */
function echoRow(rounds = []) {
  const isShown = (e) => !e.to && rounds.some((r) => r.order.followUpOf && r.order.text === e.text && isInThreadOf(e.orderID, r.order.id));
  const chips = ui.echoes
    .map((e, i) => ({ e, i }))
    .filter(({ e }) => recordOf(e.orderID) && !isShown(e))
    .map(({ e, i }) =>
      button("openEcho", i, `<span class="mono">${e.to ? `told ${escape(e.to)}` : "followed up"}</span><span class="clip">“${escape(e.text)}”</span>`, {
        look: "echo",
        name: `${e.to ? `You told ${e.to}` : "You followed up"}: ${e.text}. Open it`,
      }),
    );
  return chips.length ? `<div class="echoes">${chips.join("")}</div>` : "";
}

/* ---------- What its buttons and keys do ---------- */

const THREAD_ACTIONS = {
  toggleRow(id) {
    ui.opened[id] = !ui.opened[id];
  },
  openTask(value) {
    const [orderID, taskID] = value.split("|");
    const isInner = ui.card === orderID;
    if (!isInner) ACTIONS.openCard(orderID);
    Object.assign(ui, { cardTask: taskID, cardTaskIsInner: isInner });
  },
  closeTask() {
    ui.cardTask = null;
  },
  openEcho(index) {
    const e = ui.echoes[Number(index)];
    if (!e || !recordOf(e.orderID)) return;
    ACTIONS.openCard(e.orderID);
    Object.assign(ui, { cardTask: e.taskID, cardTaskIsInner: false });
  },
};

document.addEventListener("input", ({ target }) => {
  if (target.id !== "reply-text") return;
  const key = $("#card-reply").dataset.target;
  if (!key) return;
  ui.replies[key] = target.value;
  // Kept through a restart, as the order box's words are (typing.js).
  keepDraft(REPLY_BOX + key, target.value);
  if (ui.replyError?.key === key) ui.replyError = null;
  if (ui.replyMoved?.key === key) ui.replyMoved = null;
  const record = recordOf(ui.card);
  if (record) drawReply(record);
});
document.addEventListener("keydown", (event) => {
  if (event.target.id !== "reply-text" || event.key !== "Enter") return;
  // A Return that picks a word in an input method is not a Return.
  if (event.isComposing || event.keyCode === 229 || event.shiftKey) return;
  event.preventDefault();
  event.stopPropagation();
  if (event.altKey) document.execCommand("insertText", false, "\n");
  else sendReply();
});
document.addEventListener("click", (event) => {
  if (event.target.closest("#reply-send")) sendReply();
});
