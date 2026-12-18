"use strict";
/* GitHub and sign-ins: the cards on which the King runs, or does not run, a
   GitHub action a court member asked for, and the Integrations page with a
   sign-in button for every tool and for gh.

   A court member's commands cannot reach GitHub, so it asks, and the app runs
   the exact command shown here only after the King's click, with the King's
   own gh sign-in. Nothing here runs anything: the buttons send
   runGitHubAction or declineGitHubAction, and the court does the rest. */

const ACTION_WORDS = {
  waiting: { word: "Waiting for you", colour: "cyan" },
  running: { word: "Running", colour: "warm" },
  done: { word: "Done", colour: "cyan" },
  failed: { word: "Did not succeed", colour: "red" },
  declined: { word: "Not run", colour: "" },
  withdrawn: { word: "Not run", colour: "" },
};

/** What the window makes of an action changing. */
function githubActionChanged(action) {
  const who = nameOf(action.persona);
  if (action.ranByItself) {
    if (action.status === "running") tell(`Running by itself (${action.ranBecause || "Auto for safe steps"}): ${action.summary}`);
    else if (action.status === "done") tell(`Ran by itself: ${action.summary}`);
    else if (action.status === "failed") tell(`Ran by itself and did not succeed: ${action.summary}`);
  } else if (action.status === "waiting") {
    fly(action.delegationID, "box");
    tell(`${who} needs your click for a GitHub action: ${action.summary}. Nothing is run before your click.`);
  } else if (action.status === "done") tell(`GitHub action done: ${action.summary}`);
  else if (action.status === "failed") tell(`GitHub action did not succeed: ${action.summary}`);
  else if (action.status === "withdrawn") tell(`${who}'s task ended, so its GitHub action was not run.`);
}

/** The words under a command: who runs it, and as whom. */
function runsAsWords() {
  const login = githubLogin();
  const as = login ? `your own GitHub sign-in, ${escape(login.login)}` : "your own GitHub sign-in";
  return `Nothing is run before your click. The app runs it once, as you, with ${as}, outside the court's sandbox. No token is given to any model.`;
}

/** Shown on a card when gh cannot run it as things stand. */
function githubTrouble() {
  const { state } = court.github;
  if (state === "signedIn" || state === "unknown" || state === "checking") return "";
  const words = {
    notInstalled: "GitHub's own program, gh, is not on this Mac, so this cannot run yet. Install it with <code>brew install gh</code>, then sign in.",
    signedOut: "Nobody is signed in to GitHub on this Mac, so this would fail. Sign in first.",
    unusable: escape(court.github.problem || "gh cannot be used as it is."),
  }[state];
  const signIn = state === "notInstalled" ? "" : button("signInToGitHub", "", "Sign in to GitHub", { look: "button small" });
  return `<div class="fact bad">${ICONS.warning}<span>${words}</span>${signIn}</div>`;
}

/** One action that waits for the King: what it is, why, the exact command, and the two choices. */
function askBlock(action, { inCard = false } = {}) {
  const who = nameOf(action.persona);
  const asked = toDate(action.createdAt);
  const writes = action.kind === "create_repo";
  const isRunning = action.status === "running";
  const run = button("runGitHubAction", action.id, writes ? "Make it on GitHub" : "Run it", {
    look: "button small main",
    name: `${writes ? "Make it on GitHub" : "Run it"}: ${action.command}`,
  });
  const decline = button("declineGitHubAction", action.id, "Don't run", { look: "button small ghost", name: `Don't run: ${action.command}` });
  const open = inCard ? "" : button("openCard", action.orderID, "Open order", { look: "button small", name: `Open the order ${who} is working on` });
  // While it runs there is nothing to choose, but there is always somewhere to go: its order, or its task's work.
  const watch = inCard
    ? button("openTask", `${action.orderID}|${action.delegationID}`, "See its work", { look: "button small", name: `See the work of ${who}'s task` })
    : open;
  const choices = isRunning ? `${watch}<span class="spacer"></span><span class="note" role="status">Running…</span>` : `${open}<span class="spacer"></span>${decline}${widerRuns(action)}${run}`;
  return `<section class="ask ${writes ? "writes" : ""}" aria-label="${escape(`${who} needs your click for a GitHub action`)}" data-key="ask:${escape(action.id)}">
    <div class="ask-top">${emblem(action.persona, 0.08)}<b>${escape(who)}</b> <span class="note">needs your click, on GitHub</span><span class="spacer"></span><span class="mono mute">${clock(asked)}</span></div>
    <p class="ask-what">${escape(action.summary)}</p>
    <p class="note ask-why">${escape(action.reason)}</p>
    <p class="label">${writes ? "Your click changes GitHub, once" : "Your click runs this, once"}</p>
    <code class="command">${escapeCommand(action.command)}</code>
    <p class="note">${runsAsWords()}</p>${action.whyItWaits ? `<p class="note">Auto for safe steps is on here. ${escape(action.whyItWaits)}</p>` : ""}${githubTrouble()}
    <div class="actions">${choices}</div></section>`;
}

/**
 * For a step that only reads: a click that reaches further than this one step. For this task lets the same kind run
 * without a click until the task ends; Make it standing sets the folder's switch for the kind to run without asking,
 * which only a trusted folder takes, and Settings > Working folder takes back.
 */
const READING_KINDS = ["list_repos", "view_repo"];
function widerRuns(action) {
  if (!READING_KINDS.includes(action.kind)) return "";
  const what = action.kind === "list_repos" ? "listing repositories" : "showing a repository";
  const task = button("runGitHubActionForTask", action.id, "Run for this task", {
    look: "button small ghost",
    name: `Run it, and let ${what} run without a click for the rest of this task: ${action.command}`,
    tip: `Later, ${what} runs without asking until this task ends`,
  });
  const trusted = !!court.standing.folderRules?.given;
  const standing = trusted
    ? button("runGitHubActionStanding", action.id, "Make it standing", {
        look: "button small ghost",
        name: `Run it, and let ${what} run without a click in this folder from now on: ${action.command}`,
        tip: `From now on, ${what} runs without asking in this folder. Settings > Working folder takes it back.`,
      })
    : "";
  return task + standing;
}

/** The actions above the order box: the King answers them without opening anything. */
const SHOWN_ASKS = 2;
function askRows() {
  const asks = court.githubActions.filter(isAsking);
  const rows = asks.slice(0, SHOWN_ASKS).map((a) => askingPart(() => askBlock(a)));
  if (asks.length > SHOWN_ASKS) {
    const next = asks[SHOWN_ASKS];
    rows.push(`<div class="asked">${button("openCard", next.orderID, `${asks.length - SHOWN_ASKS} more GitHub actions wait for you`, { look: "text-button" })}</div>`);
  }
  return rows;
}

/** At the top of an order's card: what its tasks wait on the King for. */
function cardAsks(record) {
  const asks = court.githubActions.filter((a) => a.orderID === record.order.id && isAsking(a));
  return asks.map((a) => askBlock(a, { inCard: true })).join("");
}

/** Whether an action is on a card for the King to answer: waiting for the click, or running after it. */
const isAsking = (a) => !a.ranByItself && (a.status === "waiting" || a.status === "running");

/** Under a task: every GitHub action it asked for that has ended, or runs by itself, with what gh said. */
function taskActions(task) {
  return actionsOfTask(task.id)
    .filter((a) => !isAsking(a) && a.status !== "waiting")
    .map((a) => {
      const state = a.ranByItself && a.status !== "failed" ? { ...ACTION_WORDS[a.status], word: `${ACTION_WORDS[a.status].word}, by itself` } : ACTION_WORDS[a.status];
      const said = a.result ? `<details><summary class="note">What happened</summary><pre class="said">${escape(a.result)}</pre></details>` : "";
      return `<div class="fact ${a.status === "failed" ? "bad" : ""}">${a.status === "failed" ? ICONS.warning : ICONS.info}<span><b>GitHub</b> · ${escape(a.summary)} <span class="mono ${state.colour}">${state.word.toLowerCase()}</span><code class="command">${escapeCommand(a.command)}</code>${said}</span></div>`;
    })
    .join("");
}

/* ---------- Signing in ---------- */

/** What a sign-in the King started says now, if one was started. */
function signInNote(id) {
  const progress = court.signIns[id];
  if (!progress) return "";
  const colour = progress.stage === "failed" ? "red" : progress.stage === "done" ? "cyan" : "warm";
  return `<p class="note sign-in ${colour}" role="status">${escape(progress.detail)}</p>`;
}

/** The button that signs in to one account, and how it does it. */
function signInButton(account, backend) {
  const again = account.readiness.ready;
  const label = again ? "Sign in again" : "Sign in";
  const how = account.signsInFromApp ? "Opens the sign-in page in your browser" : `Opens the Terminal with ${account.signInCommand}`;
  return button("signIn", account.id, label, {
    look: `button small ${again ? "ghost" : "main"}`,
    name: `${label} to ${backend.displayName}: ${account.label}`,
    tip: how,
  });
}

/** How an account signs in, in one line under it. */
function signInHow(account) {
  if (account.signsInFromApp) return "Sign in opens the sign-in page in your browser; the court checks again by itself when you are done.";
  return `Sign in opens the Terminal with <code>${escapeCommand(account.signInCommand)}</code>; finish there, then choose Check again.`;
}

const GH_STATES = {
  unknown: { word: "Not checked yet", colour: "warm" },
  checking: { word: "Checking…", colour: "warm" },
  notInstalled: { word: "Not installed", colour: "warm" },
  signedOut: { word: "Not signed in", colour: "warm" },
  signedIn: { word: "Signed in", colour: "cyan" },
  unusable: { word: "Cannot be used", colour: "red" },
};

function githubGroup() {
  const gh = court.github;
  const state = GH_STATES[gh.state] || GH_STATES.unknown;
  const version = gh.version ? ` <span class="mono mute">${escape(gh.version)}</span>` : "";
  const logins = gh.logins
    .map(
      (l) =>
        `<li><b>${escape(l.login)}</b> <span class="note">on ${escape(l.host)}${l.isActive ? " · in use" : ""}${l.works ? "" : " · failed its check"}</span></li>`,
    )
    .join("");
  const install = gh.state === "notInstalled" ? `<p class="note">Install it with <code>brew install gh</code>, then sign in.</p>` : "";
  const problem = gh.state === "unusable" && gh.problem ? `<p class="note red">${escape(gh.problem)}</p>` : "";
  const checking = gh.state === "checking";
  const check = button("checkGitHub", "", checking ? "Checking…" : "Check again", { look: "button small", more: checking ? "disabled" : "" });
  const signIn = button("signInToGitHub", "", gh.state === "signedIn" ? "Sign in again" : "Sign in to GitHub", {
    look: `button small ${gh.state === "signedIn" ? "ghost" : "main"}`,
    tip: "Opens the Terminal with gh auth login",
  });
  return group(
    "GitHub",
    `<span class="spacer"></span>${check}`,
    `<p>The court's own commands cannot reach GitHub. When a task needs it (to list, show or copy a repository, or to make one), it asks, and a card shows you the exact command. The app runs it with this sign-in only after your click, or by itself in a trusted folder set to Auto for safe steps (Settings &gt; Working folder). No token is given to any model.</p>
    ${item(
      `<div class="item-row"><div class="words"><span>GitHub CLI (gh)${version}</span><span class="note">${escape(gh.path || "GitHub's own program, on this Mac")}</span></div><span class="chip ${state.colour}">${state.word}</span>${signIn}</div>${logins ? `<ul class="logins">${logins}</ul>` : ""}${install}${problem}
      <p class="note">Sign in opens the Terminal with <code>gh auth login</code>; finish there, then choose Check again.</p>${signInNote("github")}`,
    )}`,
    "github",
  );
}

function toolSignInGroup() {
  const tools = court.backends.map((b) => {
    const rows = b.accounts
      .map(
        (a) =>
          `<div class="item-row"><div class="words"><span>${escape(a.label)}</span><span class="note">${a.readiness.ready ? "Signed in" : readinessWords(a.readiness)}</span></div>${signInButton(a, b)}</div>${signInNote(a.id)}`,
      )
      .join("");
    const how = b.accounts[0] ? `<p class="note">${signInHow(b.accounts[0])}</p>` : "";
    return item(
      `<div class="item-row"><span class="caps cyan">${escape(b.displayName)}</span><span class="spacer"></span><span class="chip ${b.readiness.ready ? "cyan" : "warm"}">${readinessWords(b.readiness)}</span></div>${rows}${how}`,
    );
  });
  return group(
    "Tools",
    `<span class="spacer"></span>${checkButton()}`,
    `<p>The court runs on your own sign-ins to these tools. Add more accounts on the Accounts page.</p>${tools.join("")}`,
    "signIns",
  );
}

function integrationsPage() {
  return githubGroup() + toolSignInGroup();
}
