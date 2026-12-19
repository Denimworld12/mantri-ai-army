"use strict";
/* The terminal pane under the court: the King's own shell, run by the app as
   the King, in the working folder, outside every sandbox. It is not the
   court's: no member's tool reaches it, and nothing typed or shown here goes
   to a model.

   xterm.js (xterm/, MIT) draws it; it is the one library the page uses. The
   app runs the shell and passes its bytes, as base64, both ways:

     to the app    openTerminal {id, folder, columns, rows}, terminalInput {id, data},
                   resizeTerminal {id, columns, rows}, closeTerminal {id}
     from the app  terminalStarted(id, folder), terminalOutput(id, data), which
                   answers once the bytes are written, and terminalEnded(id, how),
                   with how one of {code}, {signal} or {failure};
                   and setScreenReader(isOn), whether a screen reader runs

   A frame for another system runs its own shell behind the same messages. */

const pane = {
  isOpen: false,
  term: null,
  fit: null,
  id: null, // the shell on show, while it runs
  count: 0,
  folder: null, // where it started, as the app says
  height: 260,
  // A screen reader such as VoiceOver runs, as the app says (setScreenReader).
  screenReader: false,
};

const TERMINAL_INTRO = "This is your own terminal, not the court's: your shell, run as you, outside every sandbox. No member of the court can see it or type in it.";

/* ---------- Showing it ---------- */

// Said by a screen reader when a command prints more than it reads aloud.
Terminal.strings.tooMuchOutput = "More came than can be read aloud; move through the lines to read it.";

function makeTerminal() {
  const term = new Terminal({
    fontFamily: '"MANTRI Mono", ui-monospace, Menlo, monospace',
    fontSize: 12.5,
    lineHeight: 1.2,
    cursorBlink: true,
    scrollback: 5000,
    screenReaderMode: pane.screenReader,
    theme: {
      background: "#080b16",
      foreground: "#dfe3ef",
      cursor: "#7cd9ff",
      cursorAccent: "#04202d",
      selectionBackground: "#1d3044",
      black: "#151b33",
      red: "#ff7f6e",
      green: "#8fdcaa",
      yellow: "#f7c56e",
      blue: "#7ca8ff",
      magenta: "#d59cff",
      cyan: "#7cd9ff",
      white: "#b9bfd3",
      brightBlack: "#5b6b90",
      brightRed: "#ffa597",
      brightGreen: "#b2f0c6",
      brightYellow: "#ffdc9a",
      brightBlue: "#a9c6ff",
      brightMagenta: "#e6c1ff",
      brightCyan: "#b4ebff",
      brightWhite: "#f3f5fc",
    },
    // A link a program prints opens in the King's browser, as a link in a report does.
    linkHandler: { activate: (event, uri) => post("openLink", { _0: uri }) },
  });
  const fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  term.open($("#terminal-screen"));
  // The window's own keys (keys.js), such as the one that hides the pane, are never typed into the shell.
  term.attachCustomKeyEventHandler((event) => !boundCommand(event));
  term.onData((data) => typeIn(new TextEncoder().encode(data)));
  term.onBinary((data) => typeIn(Uint8Array.from(data, (c) => c.charCodeAt(0) & 255)));
  term.onResize(({ cols, rows }) => pane.id && post("resizeTerminal", { id: pane.id, columns: cols, rows }));
  new ResizeObserver(() => pane.isOpen && fitTerminal()).observe($("#terminal-screen"));
  Object.assign(pane, { term, fit });
}

function fitTerminal() {
  try {
    pane.fit.fit();
  } catch {
    // Not laid out yet; the next resize fits it.
  }
}

function showTerminal() {
  if (!pane.term) makeTerminal();
  pane.isOpen = true;
  setTerminalHeight(pane.height);
  $("#terminal").hidden = false;
  document.body.classList.add("has-terminal");
  fitTerminal();
  if (!pane.id) startShell();
  pane.term.focus();
}

function hideTerminal() {
  const hadFocus = $("#terminal").contains(document.activeElement);
  pane.isOpen = false;
  $("#terminal").hidden = true;
  document.body.classList.remove("has-terminal");
  if (hadFocus) mainPlace()?.focus({ preventScroll: true });
}

function setTerminalHeight(height) {
  const most = Math.max(140, innerHeight - 300);
  pane.height = Math.round(Math.min(Math.max(height, 140), most));
  document.body.style.setProperty("--terminal-height", `${pane.height}px`);
}

/** The pane's top strip. */
function drawTerminal() {
  const el = $("#terminal");
  el.inert = !!ui.dialog;
  const where = pane.folder ? `<span class="where clip" tabindex="0" role="note" aria-label="${escape(`In ${pane.folder}`)}" data-tip="${escape(pane.folder)}">${escape(lastFolder(pane.folder))}</span>` : "";
  put(
    "#terminal > header",
    `<span class="label">Terminal</span><span class="whose">your own, not the court's</span>${where}` +
      `<span class="tools">${iconButton("newShell", "", "New Shell", "restart")}${iconButton("toggleTerminal", "", withKeys("Hide Terminal", "terminal"), "down")}</span>`,
  );
}

/** From the app: whether a screen reader runs. While one does, the pane keeps a
    copy of its lines that the reader can move through, and reads aloud what a
    command prints. Otherwise it keeps none: the copy costs time on every line drawn. */
function setScreenReader(isOn) {
  pane.screenReader = !!isOn;
  if (pane.term) pane.term.options.screenReaderMode = pane.screenReader;
}

/* ---------- The shell ---------- */

function startShell() {
  pane.id = `shell-${++pane.count}`;
  pane.folder = null;
  const { term } = pane;
  term.write(`\x1b[2m${TERMINAL_INTRO}\x1b[0m\r\n`);
  post("openTerminal", { id: pane.id, folder: court.workspacePath ?? null, columns: term.cols, rows: term.rows });
}

function typeIn(bytes) {
  if (pane.id) post("terminalInput", { id: pane.id, data: toBase64(bytes) });
  // After the shell has ended, Return starts a new one.
  else if (bytes.length === 1 && bytes[0] === 13) startShell();
}

function toBase64(bytes) {
  let text = "";
  for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(text);
}

/** From the app: the shell is running, in `folder`. */
function terminalStarted(id, folder) {
  if (id !== pane.id) return;
  pane.folder = folder;
  drawSoon();
}

/** From the app: bytes the shell wrote. Answers once they are on the screen, so the app sends no faster than they are drawn. */
function terminalOutput(id, data) {
  if (id !== pane.id) return;
  const bytes = Uint8Array.from(atob(data), (c) => c.charCodeAt(0));
  return new Promise((resolve) => pane.term.write(bytes, resolve));
}

/** From the app: the shell has gone, or could not start. */
function terminalEnded(id, how) {
  if (id !== pane.id) return;
  pane.id = null;
  const why = how.failure ?? (how.signal ? `The shell was ended by signal ${how.signal}.` : `The shell ended (exit ${how.code}).`);
  pane.term.write(`\r\n\x1b[2m${why} Press Return for a new one.\x1b[0m\r\n`);
  drawSoon();
}

/* ---------- What its buttons and keys do ---------- */

Object.assign(ACTIONS, {
  toggleTerminal() {
    if (pane.isOpen) hideTerminal();
    else showTerminal();
  },
  newShell() {
    if (pane.id) post("closeTerminal", { id: pane.id });
    pane.id = null;
    pane.term.reset();
    startShell();
    pane.term.focus();
  },
});

/* Its top edge is dragged to make it taller or shorter. */
$("#terminal-edge").addEventListener("pointerdown", (event) => {
  if (event.button !== 0) return;
  event.preventDefault();
  const edge = event.currentTarget;
  edge.setPointerCapture(event.pointerId);
  const move = (e) => setTerminalHeight(innerHeight - e.clientY);
  const stop = () => {
    edge.removeEventListener("pointermove", move);
    edge.removeEventListener("pointerup", stop);
    edge.removeEventListener("pointercancel", stop);
  };
  edge.addEventListener("pointermove", move);
  edge.addEventListener("pointerup", stop);
  edge.addEventListener("pointercancel", stop);
});

addEventListener("resize", () => pane.isOpen && setTerminalHeight(pane.height));
