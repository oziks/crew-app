import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { browserConfig, pageUrl, removeProfile } from "./browser.mjs";

test("each agent's browser: installed Chrome, headless, isolated (no shared profile), its own output dir, never Alex's", () => {
  const dir = mkdtempSync(join(tmpdir(), "browser-"));
  const c = browserConfig(dir, 7);
  assert.equal(c.type, "stdio");
  assert.match(c.args[0], /@playwright\/mcp\/cli\.js$/);
  const flag = (f) => c.args[c.args.indexOf(f) + 1];
  assert.equal(flag("--browser"), "chrome");
  assert.ok(c.args.includes("--headless"));
  assert.ok(c.args.includes("--isolated"), "its profile in memory: parallel agents never lock one");
  assert.ok(!c.args.includes("--user-data-dir"));
  assert.ok(!c.args.includes("--storage-state"), "no session known: a blank browser");
  assert.equal(flag("--output-dir"), join(dir, "agent-7", "out"));
  assert.ok(existsSync(flag("--output-dir")));
  assert.ok(!browserConfig(dir, 7, { headed: true }).args.includes("--headless"));
  assert.equal(pageUrl("### Page\n- Page URL: http://localhost:3000/x\n- Page Title: t"), "http://localhost:3000/x");
});

test("an agent starts with Alex's saved sessions, in a state file of its own (mode 600), removed when it ends", () => {
  const dir = mkdtempSync(join(tmpdir(), "browser-"));
  const state = { cookies: [{ name: "sid", value: "x", domain: "app.example.com", path: "/" }], origins: [] };
  const c = browserConfig(dir, 8, { state });
  const file = c.args[c.args.indexOf("--storage-state") + 1];
  assert.equal(file, join(dir, "agent-8", "state.json"));
  assert.ok(c.args.includes("--isolated"));
  assert.deepEqual(JSON.parse(readFileSync(file, "utf8")), state);
  assert.equal(statSync(file).mode & 0o777, 0o600);
  assert.ok(!browserConfig(dir, 8, { state: { cookies: [], origins: [] } }).args.includes("--storage-state"), "empty sessions: none");
  assert.ok(!existsSync(file), "and the old file gone");
  browserConfig(dir, 8, { state });
  assert.equal(removeProfile(dir, 8), true);
  assert.ok(!existsSync(file), "an ended agent's sessions go with it");
  assert.ok(existsSync(join(dir, "agent-8", "out")), "its screenshots stay");
});
