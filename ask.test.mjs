import assert from "node:assert/strict";
import { test } from "node:test";
import { feed } from "./ask.mjs";

const run = (...chunks) => {
  const state = { text: "", pasting: false, done: false, cancelled: false };
  for (const c of chunks) feed(state, c);
  return state;
};

test("typed text, backspace, Enter submits", () => {
  assert.deepEqual(run("Fiz", "\x7f", "x it\r"), { text: "Fix it", pasting: false, done: true, cancelled: false });
});

test("a pasted text keeps its newlines, only a typed Enter submits", () => {
  const s = run("\x1b[200~Line one\r\nLine two\rLine three\x1b[201~", " ok");
  assert.deepEqual([s.text, s.done], ["Line one\nLine two\nLine three ok", false]);
  assert.equal(run("\x1b[200~a\nb\x1b[201~\r").done, true);
});

test("Esc or Ctrl-C cancels", () => {
  assert.equal(run("abc\x1b").cancelled, true);
  assert.equal(run("abc\x03").cancelled, true);
  assert.deepEqual([run("ab\x1b[Dc").text, run("ab\x1b[Dc").cancelled], ["abc", false]); // an arrow is not Esc
});
