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
/** How many of a task's newest steps show in the thread while it works; its work view has them all. */
const LIVE_STEP_LIMIT = 4;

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
  // A task gone quiet is prompted from here; one with no session keeps the words until it carries on (waits.js).
  const tellTask = (t) => ({
    kind: "task",
    task: t,
    key: `task:${t.id}`,
    hint: isHeldTask(t)
      ? `Write to ${nameOf(t.persona)}; it reads it when it carries on`
      : t.interruptedAt
        ? `Tell ${nameOf(t.persona)} what to do instead`
        : stallOf(t.id)
          ? `Prompt ${nameOf(t.persona)} in your own words`
          : `Your command to ${nameOf(t.persona)}`,
  });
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
  const who = target.kind === "task" && nameOf(target.task.persona);
  tell(target.kind === "task" ? (isHeldTask(target.task) ? `Saved for ${who}.` : `Sent to ${who}.`) : "Sent to MANTRI as a follow-up.");
  draw();
  $("#reply-text")?.focus({ preventScroll: true });
}

/** What the court refused of a reply goes back into the box it was written in. */
function replyRefused({ orderID, delegationID, text, reason }) {
  if (!delegationID) ui.givenAgain.delete(orderID);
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

/** One row: a small speaker label, the message and its time. A long message is cut short, with a way to open it.
    `after` is HTML put under the message, such as a button that acts on it. */
function threadRow(row) {
  const time = row.isWriting ? "writing" : row.at === Infinity ? running(row.since) : row.at ? clock(row.at) : "";
  let message = row.html;
  if (row.text != null) {
    const isLong = row.text.length > 5 * THREAD_WIDTH || row.text.split("\n").length > 5;
    const isOpen = !!ui.opened[row.id];
    const body = row.isMarkdown ? proseOrPlain(row.text) : `<p>${inline(row.text)}</p>`;
    message =
      (row.to ? `<span class="to mono">to ${escape(row.to)}</span>` : "") +
      `<div class="${isLong && !isOpen ? "cut" : ""}">${body}</div>` +
      (isLong ? button("toggleRow", row.id, isOpen ? "Show less" : "Show all", { look: "text-button", name: lineToggleName(isOpen, row.who, row.text) }) : "");
  }
  if (row.after) message += row.after;
  const tag = row.tag ? `<span class="tag mono">${escape(row.tag)}</span>` : "";
  return `<div class="trow is-${row.kind}${row.isBad ? " bad" : ""}${row.isWriting ? " is-writing" : ""}${row.tag ? ` is-${row.tag}` : ""}" data-row="${escape(row.id)}"><span class="who mono">${escape(row.who)}</span><div class="msg">${tag}${message}</div><time class="mono">${time}</time></div>`;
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

/** What a task has done since the King or MANTRI last spoke to it, as the thread shows it while it works:
    its own newest words, which say first what long work is about to do, and its newest steps.
    `isAfterWord` is set when someone did speak to it, so the steps are its work on that word. */
function liveSteps(record, task) {
  if (!holdsActivity(record)) return { isAfterWord: false, headsUp: null, steps: [], earlier: 0 };
  const lines = record.activity.filter((a) => a.delegationID === task.id);
  const word = lines.findLastIndex((a) => a.kind === "told" || a.kind === "steered" || a.kind === "answered" || a.kind === "interrupted");
  const since = lines.slice(word + 1);
  const steps = since.filter((a) => a.kind === "tool" || a.kind === "refused");
  return {
    isAfterWord: word >= 0,
    headsUp: since.findLast((a) => a.kind === "said") || null,
    steps: steps.slice(-LIVE_STEP_LIMIT),
    earlier: Math.max(0, steps.length - LIVE_STEP_LIMIT),
  };
}

/** The newest steps as a short tree: each command with how it came back, the newest still running. */
function liveStepList(steps) {
  const items = steps.map((line, i) => {
    if (line.kind === "refused") return `<li class="is-refused"><span class="branch mono red">└ refused or failed</span> <span class="mono">${escapeCommand(line.text.split("\n")[0])}</span></li>`;
    const next = steps[i + 1];
    const branch = next?.kind === "refused" ? "" : ` <span class="branch mono">└ ${next ? "done" : "running…"}</span>`;
    return `<li class="is-tool"><span class="cmd mono">${escapeCommand(line.text.split("\n")[0])}</span>${branch}</li>`;
  });
  return `<ol class="live-steps" aria-live="off">${items.join("")}</ol>`;
}

/** What Interrupt does, shown on hover and read out with its name. */
const INTERRUPT_TIP = "Stop this turn now. The task is not ended: what it did is kept, and it waits for your word.";
const interruptButton = (task) =>
  button("interruptTask", task.id, "Interrupt", {
    look: "text-button interrupt",
    name: `Interrupt ${nameOf(task.persona)}'s work: ${task.summary}. ${INTERRUPT_TIP}`,
    tip: INTERRUPT_TIP,
  });
const carryOnButton = (task) =>
  button("carryOnTask", task.id, "Let it carry on", { look: "text-button", name: `Let ${nameOf(task.persona)} carry on: ${task.summary}` });

/** The live row of a task at work: who, its heads-up, its newest steps, and a way to interrupt it.
    `isInTaskThread` is for the task's own thread, which shows its words already and sits beside its work. */
function workingRow(record, task, isInTaskThread = false) {
  const who = escape(nameOf(task.persona));
  // Waiting for a sign-in, even after an interruption: it carries on by itself once signed in (waits.js).
  const signIn = signInWaitOf(task.id);
  if (signIn) {
    return {
      id: `working:${task.id}`,
      kind: "held",
      who: "sign-in",
      at: Infinity,
      since: toDate(signIn.since),
      html: `<p class="sign-in-wait"><b>${who}</b> · waits for a sign-in to ${escape(toolName(signIn.backend))}. It carries on by itself once you sign in, or move it to another tool, on its Sign-in card.</p>`,
    };
  }
  if (task.interruptedAt) {
    return {
      id: `working:${task.id}`,
      kind: "held",
      who: "interrupted",
      at: Infinity,
      since: toDate(task.interruptedAt),
      html: `<p><b>${who}</b> · waits for your word. Tell it what to do instead, or let it carry on where it stopped.</p><div class="live-actions">${carryOnButton(task)}</div>`,
    };
  }
  if (questionOf(task.id)) {
    return {
      id: `working:${task.id}`,
      kind: "waits",
      who: "waiting",
      at: Infinity,
      since: toDate(questionOf(task.id).askedAt),
      html: `<p><b>${who}</b> · waits for your answer; the rest of the court works on</p>`,
    };
  }
  const live = liveSteps(record, task);
  const open = isInTaskThread
    ? ""
    : button("openTask", `${record.order.id}|${task.id}`, live.earlier ? `${plural(live.earlier, "earlier step")} · Open its work` : "Open its work", {
        look: "text-button",
        name: `Open its work: ${nameOf(task.persona)}, ${task.summary}`,
      });
  const actions = `<div class="live-actions">${open}${interruptButton(task)}</div>`;
  const headsUp = !isInTaskThread && live.headsUp ? `<p class="heads-up">${inline(live.headsUp.text)}</p>` : "";
  // Before anything is on show, the member's own line says what it is doing.
  const head =
    live.isAfterWord || live.steps.length
      ? live.isAfterWord
        ? "at work on your word"
        : "at work"
      : `<span class="mono">${escapeCommand(currentStep(record, task))}</span>`;
  const html = `<p><b>${who}</b> · ${head}</p>${headsUp}${live.steps.length ? liveStepList(live.steps) : ""}${actions}`;
  return { id: `working:${task.id}`, kind: "working", who: "at work", at: Infinity, since: toDate(task.startedAt), html };
}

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
  const thread = [record, ...followUpsOf(record.order.id)];
  for (const r of thread) {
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
      // What the King wrote for it that it has not been told yet (waits.js).
      rows.push(...heldRows(task, true));
    }
    rows.push(...questionRows(r));
    if (holdsActivity(r)) {
      for (const line of r.activity) {
        const task = line.delegationID && r.delegations.find((t) => t.id === line.delegationID);
        const at = toDate(line.at);
        if (line.kind === "told") rows.push({ id: line.id, kind: "you", who: "King", at, to: task && nameOf(task.persona), text: line.text });
        else if (line.kind === "interrupted") rows.push({ id: line.id, kind: "you", who: "King", at, to: task && nameOf(task.persona), text: "Interrupted the work." });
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
      const why =
        order.failure ||
        { stopped: "Stopped by you.", setAside: "Set aside by you. Each task keeps its copy and conversation for when you take it up again." }[order.status] ||
        "It ended without a report.";
      // What came to nothing can be given again, from the newest order of the thread only.
      const after = r === thread.at(-1) ? giveAgainButton(order) : "";
      rows.push({ id: `end:${order.id}`, kind: "app", who: "court", at: ended, isBad: order.status === "failed", text: why, after });
    }
    if (order.status !== "running") continue;
    // MANTRI's reply as it is written, before the rows of work going on.
    const writing = isMantrisTurnOn(order) && writingOf(order.id);
    if (writing) rows.push(writingRow(order.id, "MANTRI", writing));
    const atWork = r.delegations.filter((t) => t.status === "running");
    for (const task of atWork) rows.push(workingRow(r, task));
    if (!atWork.length) {
      const { detail, since } = personaState("mantri");
      const quiet = court.stalls.find((s) => s.orderID === order.id && !s.delegationID);
      rows.push(
        quiet && !isWaiting(r)
          ? {
              id: `quiet:${order.id}`,
              kind: "app",
              who: "SARATHI",
              at: Infinity,
              since: toDate(since),
              isBad: true,
              text: `No word from MANTRI on this order for ${quiet.quietSeconds} seconds. It may have lost hold of it. You can wait, or stop the order and give it again.`,
              after: button("stopOrder", order.id, "Stop order", { look: "text-button", name: `Stop order: ${order.text}` }),
            }
          : isWaiting(r)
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
      else if (line.kind === "interrupted") rows.push({ id: line.id, kind: "you", who: "King", at, text: "Interrupted the work." });
      else if (line.kind === "steered") rows.push({ id: line.id, kind: "member", who: "MANTRI", at, text: line.text });
      else if (line.kind === "said") rows.push({ id: line.id, kind: "member", who, at, text: line.text });
    }
  }
  rows.push(...heldRows(task, false));
  rows.push(...taskEndRows(task));
  const writing = task.status === "running" && writingOf(record.order.id, task.id);
  if (writing) rows.push(writingRow(task.id, who, writing));
  if (isTellable(record, task)) rows.push(workingRow(record, task, true));
  return inOrder(rows);
}

/* ---------- A task's own work ---------- */

/** A task's record (record.js), whose Activity tab is the task's work as a short tree: each command with
    how it came back, what the member said, and its report. */
function sessionView(record, task) {
  const who = nameOf(task.persona);
  const stall = stallOf(task.id);
  const isLoaded = court.loadedOrderID === record.order.id;
  const lines = isLoaded ? record.activity.filter((a) => a.delegationID === task.id && a.kind !== "assigned" && a.kind !== "finished") : [];
  const isLive = isTellable(record, task);
  // Edits made one after another are one step, with a count, that opens to show each (draw.js foldEdits).
  const entries = foldEdits(lines.slice(-STEP_LIMIT));
  const firstLine = (entry) => entry?.edits?.[0] || entry;
  const lastLine = (entry) => entry?.edits?.at(-1) || entry;
  const steps = entries.map((entry, i) => {
    const line = lastLine(entry);
    const next = firstLine(entries[i + 1]);
    const when = timeTag(toDate(line.at), true);
    const branchAfter = () => {
      const branch = next?.kind === "refused" ? null : next ? "done" : isLive && !task.interruptedAt ? "running…" : "done";
      return branch ? ` <span class="branch mono">└ ${branch}</span>` : "";
    };
    if (entry.edits) {
      const key = `edits:${entry.edits[0].id}`;
      const each = entry.edits.map((edit) => editItem(edit, true)).join("");
      return `<li class="work-step is-tool is-edits"><details data-opens="${escape(key)}" ${ui.opened[key] ? "open" : ""}><summary class="cmd mono" data-key="${escape(key)}"><span class="count">${plural(entry.edits.length, "edit")}</span> ${escape(editedFiles(entry.edits))}</summary><ol class="edit-run">${each}</ol></details>${branchAfter()}${when}</li>`;
    }
    if (line.kind === "tool") return `<li class="work-step is-tool"><span class="cmd mono">${escapeCommand(line.text)}</span>${branchAfter()}${when}</li>`;
    if (line.kind === "refused") {
      const after = lastLine(entries[i - 1])?.kind === "tool";
      return `<li class="work-step is-refused"><span class="branch mono red">${after ? "└ " : ""}refused or failed</span> <span class="mono">${escapeCommand(line.text)}</span>${when}</li>`;
    }
    if (line.kind === "said") return `<li class="work-step is-said"><p>${inline(line.text)}</p>${when}</li>`;
    if (line.kind === "told" || line.kind === "steered" || line.kind === "answered") {
      return `<li class="work-step is-told"><span class="mono mute">${line.kind === "steered" ? "MANTRI" : "King"} ›</span> <span>${inline(line.text)}</span>${when}</li>`;
    }
    if (line.kind === "interrupted") return `<li class="work-step is-told"><span class="mono mute">King ›</span> <span>interrupted the work</span>${when}</li>`;
    if (line.kind === "asked") return `<li class="work-step is-asked"><span class="mono cyan">asked the King ›</span> <span>${inline(line.text)}</span>${when}</li>`;
    // A merge is one line: what became of the work, with the rest of what the court said of it a click away.
    if (isMergeLine(line)) {
      const key = `merge:${line.id}`;
      const head = mergeHeadline(line.text);
      const rest = line.text.slice(head.length).trim();
      return `<li class="work-step is-merge">${
        rest
          ? `<details data-opens="${escape(key)}" ${ui.opened[key] ? "open" : ""}><summary data-key="${escape(key)}">${inline(head)}</summary><p>${inline(rest)}</p></details>`
          : `<span>${inline(head)}</span>`
      }${when}</li>`;
    }
    return `<li class="work-step is-note"><span>${inline(line.text)}</span>${when}</li>`;
  });
  const writing = isLive && writingOf(record.order.id, task.id);
  if (writing) steps.push(`<li class="work-step is-said is-writing"><p>${inline(writing)}</p></li>`);
  const earlier = lines.length > STEP_LIMIT ? `<p class="note">${plural(lines.length - STEP_LIMIT, "earlier step")} are in the Activity panel.</p>` : "";
  const nothing = isLoaded ? (isLive && !task.interruptedAt ? "Starting…" : "Nothing was recorded.") : "Fetching what happened…";
  const report = task.result
    ? proseOrPlain(task.result, { folder: record.order.workspacePath })
    : `<p class="note">${
        !isLive
          ? "Nothing was handed back."
          : signInWaitOf(task.id)
            ? `Waiting for a sign-in to ${escape(toolName(signInWaitOf(task.id).backend))}. ${escape(who)} carries on by itself once signed in, with what it did kept.`
            : stuckOf(task.id)
            ? `Held, with what it did kept: ${escape(toolName(stuckOf(task.id).backend))} kept failing. Wait and try again, move it to another tool, or stop it, from the Held card.`
            : task.interruptedAt
            ? `Interrupted. ${escape(who)} waits for your word, with what it did kept. Tell it what to do instead, or let it carry on.`
            : `Working. ${escape(who)} hands its report to MANTRI when it is done.`
      }</p>`;
  const flag = stall ? `<div class="fact bad">${ICONS.warning}<span>${escape(stallWords([stall]))}</span></div>` : "";
  const outcome = task.outcome ? `<div class="fact">${ICONS.tray}<span>${escape(task.outcome)}</span></div>` : "";
  const activity = `${flag}<p class="label" id="work-steps-title">Its work</p><p id="work-steps-keys" class="spoken">The arrow keys go from one step's time to the next.</p>${earlier}<ol class="work-steps" tabindex="0" data-roves="time.when" aria-labelledby="work-steps-title" aria-describedby="work-steps-keys">${steps.join("") || `<li class="work-step is-note"><span>${nothing}</span></li>`}</ol>
    <div class="report-block"><span class="chip ${task.result ? "cyan" : "mute"}">${dot()}Report</span> ${report}</div>${outcome}`;
  return taskRecord(record, task, activity);
}

/* ---------- Drawing ---------- */

/** A row that has been said and stays as it is; a live row (at work, waiting) changes as it goes. */
const isSettled = (row) => row.at !== Infinity;

/** A row as one line of plain words, for the folded proceedings. */
function rowWords(row) {
  if (row.text != null) return row.text.replace(/\s+/g, " ").trim();
  const shaper = document.createElement("template");
  shaper.innerHTML = row.html;
  return [...shaper.content.querySelectorAll("p")].map((p) => p.textContent).join(" ").replace(/\s+/g, " ").trim();
}

/** The head of the proceedings: its title and the key that folds it; folded, one button that
    shows the newest line and how many there are, and opens it again. */
function threadHead(rows, title) {
  if (!ui.foldsThread) {
    return `<span class="caps" id="thread-title">${title}</span><span class="spacer"></span>${iconButton("toggleThread", "", withKeys("Fold the proceedings", "toggleThread"), "down", 'aria-expanded="true" aria-controls="thread-rows"')}`;
  }
  const newest = rows.at(-1);
  const count = plural(rows.filter(isSettled).length, "entry", "entries");
  const words = newest ? rowWords(newest) : "";
  const label = `<span class="caps" id="thread-title">${title}</span><span class="mono count">${count}</span>${newest ? `<span class="mono who">${escape(newest.who)}</span><span class="clip">${escape(words)}</span>` : ""}${ICONS.up}`;
  const name = `${withKeys("Open the proceedings", "toggleThread")}: ${count}${newest ? `. The newest, ${newest.who}: ${words}` : ""}`;
  return button("toggleThread", "", label, { look: "thread-fold", name, more: 'aria-expanded="false" aria-controls="thread-rows"' });
}

/** The thread column and its reply box. Called by drawCard once the card is in place. */
function drawThread(record) {
  const task = ui.cardTask && record.delegations.find((t) => t.id === ui.cardTask);
  const rows = task ? taskThread(record, task) : orderThread(record);
  const view = `${record.order.id}|${task?.id || ""}`;
  const log = $("#thread-rows");
  const isNewView = log.view !== view;
  // A folded thread opens again when something new is said in it. Its records coming in, for
  // the card or for a follow-up in it, bring old words, not new ones: the fold stays.
  const settled = rows.filter(isSettled).map((r) => r.id);
  const held = [record, ...followUpsOf(record.order.id)].filter(holdsActivity).length;
  if (ui.foldsThread && !isNewView && held === log.held && settled.length > log.said) ui.foldsThread = false;
  Object.assign(log, { said: settled.length, held });
  const title = task ? `Proceedings · ${escape(nameOf(task.persona))}` : "Proceedings";
  const hadFocus = $("#card-thread").contains(document.activeElement);
  put("#thread-head", threadHead(rows, title));
  $("#card-thread").classList.toggle("is-folded", ui.foldsThread);
  $(".card-main").classList.toggle("is-folded", ui.foldsThread);
  log.hidden = ui.foldsThread;
  $("#card-reply").hidden = ui.foldsThread;
  $("#thread-wait").hidden = ui.foldsThread;
  if (ui.foldsThread) {
    // The focus is not lost under the fold: it goes to the head that opens it again.
    if (hadFocus) refocus(withKey("toggleThread:"));
    // Opened again, the thread starts from its foot.
    Object.assign(log, { view, seen: null, unseen: [] });
    drawNewMark(log, []);
    return;
  }
  const isAtBottom = log.scrollTop + log.clientHeight >= log.scrollHeight - 24;
  put(log, rows.map(threadRow).join(""));
  // The thread follows what is said, unless the King has scrolled up to read: then it keeps
  // the King's place, and a mark at its foot counts what came below and goes to it.
  if (isNewView || isAtBottom || !log.seen) {
    log.scrollTop = log.scrollHeight;
    log.seen = new Set(settled);
    log.unseen = [];
  } else {
    const fresh = settled.filter((id) => !log.seen.has(id));
    for (const id of fresh) log.seen.add(id);
    log.unseen = [...log.unseen.filter((id) => settled.includes(id)), ...fresh];
  }
  log.view = view;
  drawNewMark(log, log.unseen);
  drawSavedLine(record, task);
  drawReply(record);
}

/** The mark at the foot of the thread: how many lines came below where the King is reading. */
function drawNewMark(log, unseen) {
  const mark = $("#thread-new");
  const said = unseen.length ? `${plural(unseen.length, "new entry", "new entries")} below` : "";
  mark.hidden = !said;
  // It stands just above the reply box, however tall the box has grown.
  if (said) mark.style.bottom = `${$("#card-reply").offsetHeight + 10}px`;
  const label = `${ICONS.down}<span>${said}</span>`;
  if (mark.drawnHTML !== label) {
    mark.innerHTML = label;
    mark.drawnHTML = label;
  }
  mark.ariaLabel = said && `${said}. Go to the first`;
}

/** Scrolling down to the foot of the thread has read what was new. */
document.addEventListener(
  "scroll",
  ({ target }) => {
    if (target.id !== "thread-rows" || !target.unseen?.length) return;
    if (target.scrollTop + target.clientHeight < target.scrollHeight - 24) return;
    target.unseen = [];
    drawNewMark(target, []);
  },
  true,
);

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
        ? isHeldTask(target.task)
          ? `${target.hint}. ${nameOf(target.task.persona)} has no session now, so it is saved and told to it first.`
          : target.task.interruptedAt
            ? `${target.hint}. ${nameOf(target.task.persona)} takes up its work again with your words.`
            : `${target.hint}. It goes straight to ${nameOf(target.task.persona)}, without waiting for MANTRI.`
        : target.kind === "answer"
          ? `${target.hint}. It goes straight to ${nameOf(target.question.persona)} as your answer.`
          : `${target.hint}. MANTRI takes it up as a follow-up.`;
  }
  text.style.height = "auto";
  text.style.height = `${Math.min(140, Math.max(36, text.scrollHeight))}px`;
  // With nothing written, Give is off and says why, as every button that cannot be used does (draw.js button).
  const give = $("#reply-send");
  const isEmpty = !draft.trim();
  give.toggleAttribute("data-off", isEmpty);
  if (isEmpty) {
    give.setAttribute("aria-disabled", "true");
    give.dataset.tip = NOTHING_TO_GIVE;
  } else {
    give.removeAttribute("aria-disabled");
    delete give.dataset.tip;
  }
  give.setAttribute("aria-label", isEmpty ? `Give (Return). ${NOTHING_TO_GIVE}` : "Give (Return)");
}

const NOTHING_TO_GIVE = "Write something in the box first.";

/** The parts of the card the thread needs, put in place with the card. */
const THREAD_PARTS = `<aside id="card-thread" aria-labelledby="thread-title"><header id="thread-head"></header>
  <div class="scroll" id="thread-rows" data-key="thread-rows" tabindex="0" role="log" aria-labelledby="thread-title"></div>
  <button class="thread-new" id="thread-new" data-action="jumpToNew" data-value="" data-key="jumpToNew:" hidden></button>
  <p id="thread-wait" class="is-empty" role="status"></p>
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

/* ---------- The chronicle: the whole exchange, to read ---------- */

/** The three ways the court is shown, as the switch in the bar names them, with their keys. */
const VIEWS = [
  { id: "list", word: "List", keys: "⌃⌘1", name: "The list: the talk and what awaits your word, with no card open" },
  { id: "card", word: "Card", keys: "⌃⌘2", name: "The card: one order in front, its proceedings beside it" },
  { id: "chronicle", word: "Chronicle", keys: "⌃⌘3", name: "The chronicle: the order's whole exchange, in full, by day" },
];

/** The ways the court can be shown now: the chronicle only once it is out (welcome.js). */
const shownViews = () => VIEWS.filter((v) => v.id !== "chronicle" || hasFeature("chronicle"));

/** Whether the open card is read as its chronicle. A task's own work, opened from it, is shown on the card. */
const readsChronicle = () => ui.reads && !!recordOf(ui.card) && !ui.cardTask;

/** Which way the court is shown now: "list", "card" or "chronicle". */
const currentView = () => (!ui.card ? "list" : readsChronicle() ? "chronicle" : "card");

/** Whether an entry of the chronicle is a decision the King was asked for, and how it went. */
const isDecisionRow = (row) => /^(asked|answered|withdrawn):/.test(row.id);

/** Every entry of the card's thread, in full: the card's own report is said where it came, not pointed to. */
function chronicleRows(record) {
  const own = `report:${record.order.id}`;
  return orderThread(record).map((row) => (row.id === own ? { ...row, kind: "member", who: "MANTRI", text: record.report.text, isMarkdown: true } : row));
}

/** One entry, never cut short: who, when, and all that was said. */
function chronicleRow(row) {
  const time = row.isWriting ? "writing" : row.at === Infinity ? running(row.since) : row.at ? clock(row.at) : "";
  const said =
    row.text == null
      ? row.html
      : (row.to ? `<span class="to mono">to ${escape(row.to)}</span>` : "") + (row.isMarkdown ? proseOrPlain(row.text) : `<p>${inline(row.text)}</p>`);
  return `<li class="chron-row is-${row.kind}${row.isBad ? " bad" : ""}${row.isWriting ? " is-writing" : ""}" data-row="${escape(row.id)}"><div class="chron-who"><span class="who mono">${escape(row.who)}</span><time class="mono">${time}</time></div><div class="msg">${said}${row.after || ""}</div></li>`;
}

/** The entries under a heading for each day they were said on; what goes on now comes last, under Now. */
function chronicleDays(rows) {
  const days = [];
  for (const row of rows) {
    const day = row.at === Infinity ? "Now" : row.at ? dayName(row.at) : days.at(-1)?.name || "Now";
    if (days.at(-1)?.name !== day) days.push({ name: day, rows: [] });
    days.at(-1).rows.push(row);
  }
  return days
    .map(({ name, rows }) => `<section class="chron-day" aria-label="${escape(name)}"><h3 class="caps">${escape(name)}</h3><ol>${rows.map(chronicleRow).join("")}</ol></section>`)
    .join("");
}

/** The chronicle of the open card, in place of its report and proceedings. Called by drawCard. */
function drawChronicle(record) {
  const reads = readsChronicle();
  const pane = $("#card-chronicle");
  const wasHidden = pane.hidden;
  $(".card-main").classList.toggle("reads", reads);
  $("#card-scroll").hidden = $("#card-thread").hidden = reads;
  pane.hidden = !reads;
  if (!reads) return;
  const all = chronicleRows(record);
  const rows = ui.decisionsOnly ? all.filter(isDecisionRow) : all;
  const decisions = all.filter((r) => r.id.startsWith("asked:")).length;
  const filter = button("toggleDecisionsOnly", "", ui.decisionsOnly ? "Every entry" : `Only your decisions <span class="mono">${decisions}</span>`, {
    look: "text-button",
    name: ui.decisionsOnly ? "Show every entry again" : `Show only what you were asked to decide: ${plural(decisions, "decision")}`,
    more: `aria-pressed="${!!ui.decisionsOnly}"`,
  });
  // A question waiting on the King is answered on the card, not here: one press away.
  const waits = threadQuestions(record).length;
  const toCard = waits
    ? `<p class="chron-waits">${ICONS.warning}<span>${plural(waits, "decision awaits", "decisions await")} your word on the card.</span> ${button("showView", "card", "Answer on the card (⌃⌘2)", { look: "button small main" })}</p>`
    : "";
  const empty = ui.decisionsOnly ? "Nothing was asked of you on this order." : "Nothing has been said on this order yet.";
  const head = `<header class="chron-head"><span class="caps" id="chronicle-title">Chronicle</span><span class="mono mute">${plural(rows.filter(isSettled).length, "entry", "entries")}</span><span class="spacer"></span>${filter}</header>`;
  put(pane, head + toCard + (rows.length ? chronicleDays(rows) : `<p class="note">${empty}</p>`));
  if (wasHidden) {
    pane.scrollTop = 0;
    // The switch keeps the focus it was pressed with; one lost under the card goes to the chronicle.
    if (!document.activeElement || document.activeElement === document.body || !document.activeElement.checkVisibility()) pane.focus({ preventScroll: true });
  }
}

/** The order the card and the chronicle show when no card is open: the first card of the stack, or else the
    newest order's, from the start of its thread. */
function viewOrder() {
  const open = recordOf(ui.card);
  if (open) return { record: open };
  const first = stack()[0];
  if (first) return { record: recordOf(first.orderID), key: first.key };
  let record = court.records.at(-1);
  for (const seen = new Set(); record?.order.followUpOf && recordOf(record.order.followUpOf) && !seen.has(record.order.id); ) {
    seen.add(record.order.id);
    record = recordOf(record.order.followUpOf);
  }
  return record ? { record } : null;
}

/* ---------- What its buttons and keys do ---------- */

/** Whether an order's card is open with its proceedings beside it, to fold or open. */
const canFoldThread = () => showsCourt() && !ui.page && !ui.dialog && !!recordOf(ui.card);

/** A button that gives an order that came to nothing to MANTRI again, as a follow-up in the same
    thread; once given, it waits for the new order. Nothing while the order is at work. */
function giveAgainButton(order) {
  // A set-aside order is taken up again from its card, not given again.
  if (order.status === "running" || order.status === "setAside") return "";
  if (ui.givenAgain.has(order.id)) return '<p class="note">Given again. MANTRI takes it up as a follow-up.</p>';
  return button("giveAgain", order.id, "Give it again", { look: "text-button", name: `Give the order again: ${order.text}` });
}

const THREAD_ACTIONS = {
  toggleRow(id) {
    ui.opened[id] = !ui.opened[id];
  },
  toggleThread() {
    ui.foldsThread = !ui.foldsThread;
  },
  /** Shows the court one way: "list" closes the card; "card" and "chronicle" open one if none is open. */
  showView(view) {
    if (!showsCourt() || ui.page || ui.dialog || !shownViews().some((v) => v.id === view)) return;
    if (view === "list") {
      if (ui.card) ACTIONS.closeCard();
      return;
    }
    const shown = viewOrder();
    if (!shown) return;
    if (shown.key) openWaiting(shown.key);
    else if (ui.card !== shown.record.order.id) ACTIONS.openCard(shown.record.order.id);
    ui.reads = view === "chronicle";
    if (ui.reads) ui.cardTask = null;
  },
  toggleDecisionsOnly() {
    ui.decisionsOnly = !ui.decisionsOnly;
  },
  jumpToNew() {
    const log = $("#thread-rows");
    const first = log.unseen?.length && log.querySelector(`[data-row="${CSS.escape(log.unseen[0])}"]`);
    if (first) log.scrollTop += first.getBoundingClientRect().top - log.getBoundingClientRect().top - 6;
    log.unseen = [];
    drawNewMark(log, []);
    log.focus({ preventScroll: true });
  },
  giveAgain(orderID) {
    const record = recordOf(orderID);
    if (!record || record.order.status === "running" || ui.givenAgain.has(orderID)) return;
    ui.givenAgain.add(orderID);
    ui.unread = ui.unread.filter((id) => id !== orderID);
    send({ followUp: { orderID, text: record.order.text } });
    tell("Given to MANTRI again, as a follow-up.");
  },
  openTask(value) {
    const [orderID, taskID] = value.split("|");
    const isInner = ui.card === orderID;
    if (!isInner) ACTIONS.openCard(orderID);
    Object.assign(ui, { cardTask: taskID, cardTaskIsInner: isInner, pastCard: null });
  },
  closeTask() {
    ui.cardTask = null;
  },
  interruptTask(delegationID) {
    send({ interruptTask: { delegationID } });
    tell(`Interrupting ${nameOf(taskOf(delegationID)?.persona)}.`);
  },
  carryOnTask(delegationID) {
    send({ carryOnTask: { delegationID } });
    tell(`${nameOf(taskOf(delegationID)?.persona)} carries on.`);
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
  const give = event.target.closest("#reply-send");
  if (give?.dataset.off !== undefined) tell(NOTHING_TO_GIVE);
  else if (give) sendReply();
});
