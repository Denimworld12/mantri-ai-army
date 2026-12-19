"use strict";
/* Model text drawn as HTML: headings, lists, code blocks, quotes, tables and
   rules, each keeping its inline formatting and its line breaks. The rules are
   those of MarkdownBlock in Markdown.swift.

   The text is a model's, so it is never trusted: every piece of it goes through
   `escape`, tags are only ever written here, and a link is made only for an
   address that the app is willing to hand to the browser. */

const ENTITIES = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
const escape = (text) => String(text).replace(/[&<>"']/g, (c) => ENTITIES[c]);

/** Keeps a command's flags (`--dry-run`, `-v`) on one line. */
const escapeCommand = (text) =>
  escape(text).replace(/(^|[^\p{L}\p{N}_;-])(-+[\p{L}\p{N}][\p{L}\p{N}_-]*)/gu, '$1<span class="no-wrap">$2</span>');

const isSafeLink = (address) => /^(https?:\/\/|mailto:)\S+$/i.test(address);
/** An address longer than this, shown as itself, stays plain words: it is there to be read and selected,
    and a click on so long a link would open it, not select it. */
const LONG_ADDRESS = 80;
const longAddress = (address) => `<span class="address">${escape(address)}</span>`;

/* ---------- Task keys and pull requests named in a report ---------- */

/** A task key (ALM-12, as TaskKey makes it), or a pull request named in full (acme/finder#12). */
const REFERENCE = /(?<![\p{L}\p{N}_./-])(?:([A-Z]{1,12}-\d{1,7})|([A-Za-z\d](?:[A-Za-z\d-]{0,38})\/[\w.-]{1,100})#(\d{1,7}))(?![\p{L}\p{N}_-])/gu;
/** Set while `markdown` draws a report, whose keys and pull requests are links: {folder, tasks, drawn}.
    Elsewhere words are only words. */
let referenceTasks = null;

/** The working folder of what is being read: the open card's order's, or else the court's. */
function readingFolder() {
  if (typeof court !== "object") return null;
  const record = typeof ui === "object" && ui.card ? court.records.find((r) => r.order.id === ui.card) : null;
  return record ? record.order.workspacePath : court.workspacePath;
}

/** The tasks of the folder being read, by key, made once for each report drawn. A key is a folder's own
    (TaskKey): two folders whose names start alike give the same keys, so another folder's task is never
    what a key names. Without a folder, a key that more than one task has stays words. */
function tasksByKey() {
  const refs = referenceTasks;
  if (refs.tasks) return refs.tasks;
  refs.tasks = new Map();
  const taken = new Set();
  for (const record of typeof court === "object" ? court.records : []) {
    if (refs.folder && record.order.workspacePath !== refs.folder) continue;
    for (const task of record.delegations) {
      if (!task.key) continue;
      if (refs.tasks.has(task.key)) taken.add(task.key);
      refs.tasks.set(task.key, { record, task });
    }
  }
  for (const key of taken) refs.tasks.delete(key);
  return refs.tasks;
}

/** Words of a report with the keys of tasks the window knows, and pull requests named in full, made links:
    a task's opens its work, a pull request's opens on GitHub. What each is, a pointer or the focus shows. */
function withReferences(text) {
  if (!referenceTasks) return escape(text);
  let html = "";
  let at = 0;
  for (const match of text.matchAll(REFERENCE)) {
    let link = "";
    if (match[1]) {
      const found = tasksByKey().get(match[1]);
      if (!found) continue;
      const { record, task } = found;
      // A key named twice is two links, each found again by its own place when the card is drawn again.
      const n = (referenceTasks.drawn[match[1]] = (referenceTasks.drawn[match[1]] || 0) + 1);
      const fact = `${nameOf(task.persona)}'s task: ${task.summary}\n${taskStanding(record, task).word}`;
      const name = `${match[1]}, ${fact.replace("\n", ". ")}. Open its work`;
      link = `<button class="ref mono" data-action="openTask" data-value="${escape(`${record.order.id}|${task.id}`)}" data-key="ref:${escape(match[1])}:${n}" aria-label="${escape(name)}" data-tip="${escape(fact)}">${escape(match[1])}</button>`;
    } else {
      const [, , repository, number] = match;
      const fact = `Pull request ${number} of ${repository}, on GitHub`;
      link = `<a class="ref" href="https://github.com/${escape(repository)}/pull/${number}" data-tip="${escape(fact)}">${escape(match[0])}<span class="spoken"> (${escape(fact)})</span></a>`;
    }
    html += escape(text.slice(at, match.index)) + link;
    at = match.index + match[0].length;
  }
  return html + escape(text.slice(at));
}
/** Deeper nesting than this is drawn as plain text. No report needs it, and no report may hang the window. */
const NESTING_LIMIT = 12;

/* ---------- Inside a line ---------- */

/** Where a run of exactly `length` of `mark` closes the text opened before `from`, or -1. */
function closingRun(text, from, mark, length) {
  for (let i = text.indexOf(mark, from); i >= 0; i = text.indexOf(mark, i)) {
    let end = i;
    while (text[end] === mark) end++;
    const isWordInside = mark === "_" && /[\p{L}\p{N}]/u.test(text[end] || "");
    if (end - i === length && i > from && !/\s/.test(text[i - 1]) && !isWordInside) return i;
    i = end;
  }
  return -1;
}

const EMPHASIS = { 1: ["<em>", "</em>"], 2: ["<b>", "</b>"], 3: ["<b><em>", "</em></b>"] };

/** One block's text as HTML: bold, italics, struck-through text, inline code and links.
    Inside a link's own words (`isLink`), nothing more is made a link. */
function inline(text, depth = 0, isLink = false) {
  if (depth > NESTING_LIMIT) return escape(text);
  const words = isLink ? escape : withReferences;
  let html = "";
  let at = 0; // text before this is drawn
  let i = 0;
  const unclosed = new Set(); // marks with no closing mark further on, so each is looked for once
  const draw = (until, piece, next) => {
    html += words(text.slice(at, until)) + piece;
    at = i = next;
  };
  while (i < text.length) {
    const mark = text[i];
    if (mark === "\\" && /[!-/:-@[-`{-~]/.test(text[i + 1] || "")) {
      draw(i, escape(text[i + 1]), i + 2);
      continue;
    }
    if (mark === "[" || mark === "<") {
      const rest = text.slice(i, i + 2000);
      const link = mark === "<" ? /^<([^\s<>]+)>/.exec(rest) : /^\[((?:[^\[\]\\]|\\.)+)\]\(\s*<?([^\s()<>]+(?:\([^\s()]*\)[^\s()<>]*)*)>?(?:\s+"[^"]*")?\s*\)/.exec(rest);
      const address = link && (link[2] || link[1]);
      if (link && isSafeLink(address) && address.length > LONG_ADDRESS && (!link[2] || link[1].trim() === address)) {
        draw(i, longAddress(address), i + link[0].length);
        continue;
      }
      if (link && isSafeLink(address)) {
        const label = link[2] ? inline(link[1], depth + 1, true) : escape(address);
        // Where it goes is a fact shown on hover and on focus, and read out after the words.
        const where = link[2] ? `<span class="spoken"> (${escape(address)})</span>` : "";
        draw(i, `<a href="${escape(address)}" data-tip="${escape(address)}">${label}${where}</a>`, i + link[0].length);
        continue;
      }
    }
    if (!"`*_~".includes(mark)) {
      i++;
      continue;
    }
    let start = i;
    while (text[start] === mark) start++;
    const length = start - i;
    const key = mark + length;
    if (mark === "`") {
      const end = unclosed.has(key) ? -1 : codeEnd(text, start, length);
      if (end < 0) unclosed.add(key);
      else {
        const code = text.slice(start, end);
        const isPadded = /^ .*\S.* $/s.test(code);
        draw(i, `<code>${escapeCommand(isPadded ? code.slice(1, -1) : code)}</code>`, end + length);
        continue;
      }
    } else {
      const opens = /\S/.test(text[start] || "") && !(mark === "_" && /[\p{L}\p{N}]/u.test(text[i - 1] || ""));
      const tags = mark === "~" ? length === 2 && ["<s>", "</s>"] : EMPHASIS[length];
      if (opens && tags && !unclosed.has(key)) {
        const end = closingRun(text, start, mark, length);
        if (end >= 0) {
          draw(i, tags[0] + inline(text.slice(start, end), depth + 1, isLink) + tags[1], end + length);
          continue;
        }
        unclosed.add(key);
      }
    }
    i = start;
  }
  return html + words(text.slice(at));
}

function codeEnd(text, from, length) {
  for (let i = text.indexOf("`", from); i >= 0; i = text.indexOf("`", i)) {
    let end = i;
    while (text[end] === "`") end++;
    if (end - i === length) return i;
    i = end;
  }
  return -1;
}

/** The words without their marks, for a line too short to format. */
const plainText = (text) => text.replace(/\*\*|`/g, "");

/* ---------- Blocks ---------- */

const isBlank = (line) => !line.trim();
const indentOf = (line) => line.length - line.trimStart().length;

const fenceOf = (line) => {
  const m = /^ {0,3}(`{3,}|~{3,})\s*(.*)$/.exec(line);
  return m && !(m[1][0] === "`" && m[2].includes("`")) ? { mark: m[1][0], length: m[1].length, indent: indentOf(line) } : null;
};
const headingOf = (line) => {
  const m = /^ {0,3}(#{1,6})(?:\s+(.*))?$/.exec(line);
  return m && { level: m[1].length, text: (m[2] || "").trim().replace(/(^|\s+)#+$/, "") };
};
const isRule = (line) => /^ {0,3}([-*_])\s*(?:\1\s*){2,}$/.test(line);
const underlineLevel = (line) => (/^ {0,3}=+\s*$/.test(line) ? 1 : /^ {0,3}-+\s*$/.test(line) ? 2 : 0);
const quoteContent = (line) => /^ {0,3}> ?(.*)$/.exec(line)?.[1] ?? null;

/** A list item's first line. `column` is where its text starts; lines indented that far belong to it. */
function itemOf(line) {
  const m = /^( *)(?:([-*+])|(\d{1,9})([.)]))(?:( +)(.*)|\s*)$/.exec(line);
  if (!m) return null;
  const marker = m[2] ? 1 : m[3].length + 1;
  const gap = m[5] ? (m[5].length > 4 ? 1 : m[5].length) : 1;
  return {
    number: m[3] ?? null,
    delimiter: m[2] || m[4],
    column: m[1].length + marker + gap,
    first: m[5] ? m[5].slice(gap) + m[6] : "",
  };
}
const canInterrupt = (item) => !isBlank(item.first) && (item.number === null || item.number === "1");
const startsOtherBlock = (line) => fenceOf(line) || headingOf(line) || isRule(line) || quoteContent(line) !== null;

/** A table row's cells, split on pipes that are not escaped. */
function cellsOf(line) {
  let row = line.trim();
  if (row.startsWith("|")) row = row.slice(1);
  if (row.endsWith("|") && !row.endsWith("\\|")) row = row.slice(0, -1);
  return row.split(/(?<!\\)\|/).map((cell) => cell.replaceAll("\\|", "|").trim());
}

/** Text as HTML, block by block. Anything that is no other block is a paragraph, kept as written. */
function markdown(text, folder = readingFolder()) {
  const lines = text.replaceAll("\r\n", "\n").split("\n");
  referenceTasks = { folder, tasks: null, drawn: {} };
  try {
    return blocks(lines.map((line) => line.replace(/^[ \t]+/, (space) => space.replaceAll("\t", "    "))), 0);
  } finally {
    referenceTasks = null;
  }
}

function blocks(lines, depth) {
  if (depth > NESTING_LIMIT) return `<p>${escape(lines.join("\n"))}</p>`;
  let html = "";
  let paragraph = [];
  let i = 0;
  const endParagraph = () => {
    if (paragraph.length) html += `<p>${inline(paragraph.join("\n"))}</p>`;
    paragraph = [];
  };
  // The order's own words are the page's heading, so a report's headings start two below it.
  const heading = (level, words) => `<h${Math.min(6, level + 2)} class="h${level}">${inline(words)}</h${Math.min(6, level + 2)}>`;

  while (i < lines.length) {
    const line = lines[i];
    if (isBlank(line)) {
      endParagraph();
      i++;
      continue;
    }
    if (paragraph.length && underlineLevel(line)) {
      html += heading(underlineLevel(line), paragraph.map((l) => l.trim()).join(" "));
      paragraph = [];
      i++;
      continue;
    }
    const fence = fenceOf(line);
    if (fence) {
      endParagraph();
      const closing = new RegExp(`^ {0,3}${fence.mark}{${fence.length},}\\s*$`);
      const body = [];
      for (i++; i < lines.length && !closing.test(lines[i]); i++) {
        body.push(lines[i].slice(Math.min(fence.indent, indentOf(lines[i]))));
      }
      i++;
      html += `<pre><code>${escape(body.join("\n"))}</code></pre>`;
      continue;
    }
    const title = headingOf(line);
    if (title) {
      endParagraph();
      html += heading(title.level, title.text);
      i++;
      continue;
    }
    if (isRule(line)) {
      endParagraph();
      html += "<hr>";
      i++;
      continue;
    }
    const columns = line.includes("|") && i + 1 < lines.length ? cellsOf(line) : [];
    const divider = columns.length ? cellsOf(lines[i + 1]) : [];
    if (columns.length && divider.length === columns.length && divider.every((c) => /^:?-+:?$/.test(c))) {
      endParagraph();
      let rows = "";
      for (i += 2; i < lines.length && !isBlank(lines[i]) && lines[i].includes("|"); i++) {
        const cells = cellsOf(lines[i]);
        rows += `<tr>${columns.map((_, n) => `<td>${inline(cells[n] || "")}</td>`).join("")}</tr>`;
      }
      html += `<table><thead><tr>${columns.map((c) => `<th>${inline(c)}</th>`).join("")}</tr></thead><tbody>${rows}</tbody></table>`;
      continue;
    }
    if (quoteContent(line) !== null) {
      endParagraph();
      const body = [];
      for (; i < lines.length && quoteContent(lines[i]) !== null; i++) body.push(quoteContent(lines[i]));
      html += `<blockquote>${blocks(body, depth + 1)}</blockquote>`;
      continue;
    }
    const item = itemOf(line);
    if (item && (!paragraph.length || canInterrupt(item))) {
      endParagraph();
      const list = listFrom(lines, i, depth);
      html += list.html;
      i = list.next;
      continue;
    }
    paragraph.push(line);
    i++;
  }
  endParagraph();
  return html;
}

/** The list that starts at a line, and the line after it. */
function listFrom(lines, start, depth) {
  const first = itemOf(lines[start]);
  let html = "";
  let i = start;
  const afterBlanks = (from) => {
    while (from < lines.length && isBlank(lines[from])) from++;
    return from;
  };
  for (;;) {
    const item = itemOf(lines[i]);
    const body = [item.first];
    for (i++; i < lines.length; i++) {
      const line = lines[i];
      if (isBlank(line)) {
        // A blank line keeps the item open only if what follows is indented into it.
        const next = afterBlanks(i);
        if (next === lines.length || indentOf(lines[next]) < item.column) break;
        while (i < next - 1) {
          body.push("");
          i++;
        }
        body.push("");
      } else if (indentOf(line) >= item.column) body.push(line.slice(item.column));
      else if (!itemOf(line) && !startsOtherBlock(line) && !isBlank(body.at(-1))) body.push(line.trim());
      else break;
    }
    html += item.number === null ? "<li>" : `<li value="${Number(item.number)}">`;
    html += `${blocks(body, depth + 1)}</li>`;
    // Items are siblings when blank lines between them are all there is.
    const next = afterBlanks(i);
    if (next === lines.length || itemOf(lines[next])?.delimiter !== first.delimiter || isRule(lines[next])) break;
    i = next;
  }
  const tag = first.number === null ? "ul" : "ol";
  return { html: `<${tag}>${html}</${tag}>`, next: i };
}
