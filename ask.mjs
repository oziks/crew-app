// One answer typed or pasted in the terminal, printed on stdout (nothing when cancelled). Bracketed paste keeps a
// pasted text whole, newlines included: only an Enter typed outside a paste submits. Esc or Ctrl-C cancels.
// Usage: node ask.mjs PROMPT. Echo goes to /dev/tty, so stdout can be captured.
import { openSync, writeSync } from "node:fs";

const PASTE_START = "\x1b[200~";
const PASTE_END = "\x1b[201~";

// Applies a chunk of terminal input to the state { text, pasting, done, cancelled }; returns what to echo.
export const feed = (state, chunk) => {
  let echo = "";
  let rest = chunk;
  while (rest && !state.done) {
    if (rest.startsWith(PASTE_START)) { state.pasting = true; rest = rest.slice(PASTE_START.length); continue; }
    if (rest.startsWith(PASTE_END)) { state.pasting = false; rest = rest.slice(PASTE_END.length); continue; }
    const c = rest[0];
    rest = rest.slice(1);
    if (state.pasting) {
      const ch = c === "\r" ? "\n" : c;
      if (ch === "\n" && rest[0] === "\n" && c === "\r") rest = rest.slice(1); // \r\n
      state.text += ch;
      echo += ch === "\n" ? "\r\n" : ch;
    } else if (c === "\r" || c === "\n") {
      state.done = true;
    } else if (c === "\x1b" && /^[[O]/.test(rest)) {
      rest = rest.replace(/^[[O][0-9;]*[A-Za-z~]/, ""); // arrows and other keys: ignored
    } else if (c === "\x03" || c === "\x1b") {
      state.done = state.cancelled = true;
    } else if (c === "\x7f" || c === "\b") {
      if (state.text && !state.text.endsWith("\n")) { state.text = state.text.slice(0, -1); echo += "\b \b"; }
    } else if (c >= " ") {
      state.text += c;
      echo += c;
    }
  }
  return echo;
};

if (import.meta.url === `file://${process.argv[1]}`) {
  const tty = openSync("/dev/tty", "w");
  const out = (s) => writeSync(tty, s);
  const state = { text: "", pasting: false, done: false, cancelled: false };
  out(`${process.argv[2] ?? ""}\r\n> \x1b[?2004h`);
  process.stdin.setRawMode(true);
  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (chunk) => {
    out(feed(state, chunk));
    if (!state.done) return;
    out("\x1b[?2004l\r\n");
    process.stdin.setRawMode(false);
    if (!state.cancelled) process.stdout.write(state.text.trim());
    process.exit(0);
  });
}
