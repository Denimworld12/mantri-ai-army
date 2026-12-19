"use strict";
/* The words the window uses for times, states and tools. Wherever today's
   window says the same thing, it says it in the same words. */

/* ---------- Times ---------- */

const LOCALE = window.hostLocale || undefined; // the Mac's own, from the app
const timeFormat = (options) => {
  const format = new Intl.DateTimeFormat(LOCALE, options);
  return (date) => format.format(date);
};
const clock = timeFormat({ hour: "numeric", minute: "2-digit" });
const clockWithSeconds = timeFormat({ hour: "numeric", minute: "2-digit", second: "2-digit" });
const dayAndClock = timeFormat({ day: "numeric", month: "short", hour: "numeric", minute: "2-digit" });
const dayOnly = timeFormat({ day: "numeric", month: "long" });
const dayAndYear = timeFormat({ day: "numeric", month: "long", year: "numeric" });

const isToday = (date) => date.toDateString() === new Date().toDateString();
const dayName = (date) =>
  isToday(date) ? "Today" : date.getFullYear() === new Date().getFullYear() ? dayOnly(date) : dayAndYear(date);

function elapsed(since) {
  const seconds = Math.max(0, Math.floor((Date.now() - since) / 1000));
  const minutes = Math.floor(seconds / 60);
  if (minutes < 1) return `${seconds}s`;
  if (minutes < 60) return `${minutes}m ${seconds % 60}s`;
  return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
}

/** Time that runs on. `tick` fills it in, so the HTML around it stays the same from one second to the next. */
const running = (date) => (date ? `<span data-since="${+date}"></span>` : "");
function tick(within = document) {
  for (const el of within.querySelectorAll("[data-since]")) el.textContent = elapsed(+el.dataset.since);
  // The seconds left to take an order back (exchange.js), filled in place so the buttons beside them stay as they are.
  for (const el of within.querySelectorAll("[data-until]")) el.textContent = `${Math.max(1, Math.ceil((+el.dataset.until - Date.now()) / 1000))}s`;
}

/* ---------- States ---------- */

/** What a task's state is called, its colour, and how the scene shows it. */
const TASK_STATES = {
  running: { word: "Working", colour: "warm", look: "work" },
  completed: { word: "Finished", colour: "cyan", look: "done" },
  failed: { word: "Failed", colour: "red", look: "fail" },
  stopped: { word: "Stopped", colour: "mute", look: "stop" },
  // At work in the records, but its turn was interrupted and it waits for the King's word.
  interrupted: { word: "Interrupted", colour: "cyan", look: "wait" },
  // A step of an approved plan, given out but not started: it waits for earlier steps to be merged.
  waiting: { word: "Waiting to start", colour: "cyan", look: "wait" },
};
/** A task's state: as recorded, or interrupted while it waits for the King's word. */
const taskState = (task) => TASK_STATES[task.status === "running" && isInterruptedTask(task) ? "interrupted" : task.status];
const ORDER_STATES = {
  waiting: { word: "Waiting", colour: "cyan", ending: "Waiting for MANTRI" },
  running: { word: "Under way", colour: "warm", ending: "Under way" },
  reported: { word: "Report", colour: "cyan", ending: "Reported" },
  stopped: { word: "Stopped", colour: "mute", ending: "Stopped by you" },
  failed: { word: "Failed", colour: "red", ending: "Ended with an error" },
  setAside: { word: "Set aside", colour: "mute", ending: "Set aside for later" },
};
const orderState = (record) => ORDER_STATES[isWaiting(record) ? "waiting" : record.order.status];

const READINESS_WORDS = {
  unknown: "Not checked",
  checking: "Checking",
  ready: "Ready",
  notInstalled: "Not installed",
  notSignedIn: "Not signed in",
  unusable: "Cannot be used",
  badProgramSetting: "Set path is wrong",
};
const readinessWords = (readiness) => READINESS_WORDS[caseOf(readiness)];

/** `claude --version` adds the tool's own name, which already stands beside it. */
const shortVersion = (version) => version.replace(/(.) \(Claude Code\)$/, "$1");

const plural = (count, one, many = one + "s") => `${count} ${count === 1 ? one : many}`;
const lastFolder = (path) => path.split("/").filter(Boolean).pop() || path;

/** SARATHI's word on the sessions that have gone quiet. */
function stallWords(stalls) {
  if (stalls.length > 1) return `SARATHI flagged ${stalls.length} sessions that have gone quiet.`;
  return `SARATHI flagged this: no word from ${nameOf(stalls[0].persona)} for ${stalls[0].quietSeconds} seconds.`;
}

/** What a tool can do, in one line. */
function abilityWords(abilities) {
  const parts = [
    {
      whileWorking: "takes new instructions while it works",
      betweenStretches: "takes new instructions between stretches of work",
      none: "cannot be sent new instructions",
    }[abilities.steering],
    {
      proven: "commands sandboxed, and the sandbox is confirmed at start",
      declared: "commands sandboxed, unconfirmed",
      none: "no sandbox MANTRI relies on: personas that change files cannot run on it",
    }[abilities.commandConfinement],
    {
      proven: "file changes kept to the folder by the system",
      declared: "file changes kept to the folder only by the tool's own check, not by the system",
      none: "file changes not kept to the folder",
    }[abilities.editConfinement],
  ];
  if (abilities.resumes) parts.push("continues earlier conversations");
  // A tool that hands over no partial words still works: its replies are shown once finished.
  parts.push(abilities.streamsReplies ? "replies appear as they are written" : "replies appear only once finished");
  const line = parts.join("; ");
  return line[0].toUpperCase() + line.slice(1) + ".";
}

/* ---------- The setup screen ---------- */

/** The same title, reason and steps as SetupView in CourtWindow.swift. A step is inline markdown. */
function setupWords() {
  const id = toolIDOf("mantri");
  const tool = toolName(id);
  const isCodex = id === "codex";
  const isCopilot = id === "copilot";
  const name = caseOf(court.readiness);
  const found = court.readiness[name];
  const terminal = "Open the Terminal app.";
  const comeBack = "Come back here and choose Check again.";
  switch (name) {
    case "notInstalled":
      return {
        title: `${tool} is not installed`,
        reason: isCodex
          ? `${tool} is set to run the court, through Codex, OpenAI's command-line program, using your own account. It was not found on this Mac.`
          : isCopilot
            ? `${tool} is set to run the court, through GitHub Copilot's command-line program, using your own account. It was not found on this Mac.`
            : "The court works through Claude Code, Anthropic's command-line program, using your own account. It was not found on this Mac.",
        steps: isCodex
          ? [terminal, "Install Codex by running: `brew install codex`", "Sign in by running `codex login` and following what it asks.", comeBack]
          : isCopilot
            ? [terminal, "Install GitHub Copilot by running: `brew install --cask copilot-cli`", "Sign in by running `copilot login` and following what it asks.", comeBack]
            : [terminal, "Install Claude Code by running: `curl -fsSL https://claude.ai/install.sh | bash`", "Sign in by running `claude` and following what it asks.", comeBack],
      };
    case "notSignedIn":
      return {
        title: `${tool} is not signed in`,
        reason: `${tool} ${shortVersion(found.version)} was found at ${found.path}, but nobody is signed in. The court uses your sign-in; this app never sees it.`,
        steps: [terminal, `Run \`${isCodex ? "codex login" : isCopilot ? "copilot login" : "claude auth login"}\` and follow what it asks.`, comeBack],
      };
    case "unusable":
      return {
        title: `${tool} could not be used`,
        reason: found.reason,
        steps: [
          `Open the Terminal app and run \`${id} --version\` to see what is wrong.`,
          "Once it answers, come back here and choose Check again.",
        ],
      };
    case "badProgramSetting":
      return {
        title: `${found.variable} does not point to ${tool}`,
        reason: `The ${found.variable} setting tells the app to run ${tool} from ${found.path}, but there is no program there that can be run. While the setting is there, the app looks nowhere else, so installing ${tool} again will not help.`,
        steps: [
          `Find where \`${found.variable}\` is set: in your shell's startup file, such as \`~/.zshrc\`, or with \`launchctl setenv\`.`,
          `Set it to the full path of the \`${id}\` program, which \`which ${id}\` prints in the Terminal, or remove it so the app finds ${tool} itself.`,
          "Quit the app and open it again: the setting is read only when the app starts.",
        ],
      };
    default:
      return { title: `Looking for ${tool}…`, reason: `The court works through the ${tool} program on this Mac.`, steps: [] };
  }
}
