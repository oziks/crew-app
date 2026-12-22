import assert from "node:assert/strict";
import { test } from "node:test";
import { decide, typesPassword, localUrl } from "./policy.mjs";

const cwd = "/Users/m/Projects/worktree/ticket-147";
const ask = (tool, input) => decide(tool, input, { cwd }).ask;

test("reads, local work and edits in the worktree run on their own", () => {
  for (const [tool, input] of [
    ["Read", { file_path: "/etc/hosts" }], ["Grep", { pattern: "x" }], ["Task", {}], ["TodoWrite", {}], ["WebSearch", {}],
    ["Edit", { file_path: `${cwd}/src/add.js` }], ["Write", { file_path: "src/new.test.js" }], ["Write", { file_path: "/tmp/x.json" }],
    ["Bash", { command: "npm test && git add -A && git commit -m 'fix: add'" }], ["Bash", { command: "git checkout -b fix/add" }],
    ["Bash", { command: "gh pr view 23614 --json title" }], ["Bash", { command: "rm -rf node_modules dist" }],
    ["Bash", { command: "curl -s https://api.github.com/repos/x" }], ["mcp__claude_ai_Notion__notion-fetch", { id: "p" }],
  ]) assert.equal(ask(tool, input), false, `${tool} ${JSON.stringify(input)}`);
});

test("what leaves the machine or cannot be undone waits for Alex", () => {
  for (const [tool, input] of [
    ["Bash", { command: "npm test && git push -u origin fix/add" }], ["Bash", { command: "gh pr create --fill" }],
    ["Bash", { command: "gh pr comment 1 -b ok" }], ["Bash", { command: "gh api repos/x/pulls -X POST -f title=t" }],
    ["Bash", { command: "curl -X POST https://hooks.slack.com/x -d '{}'" }], ["Bash", { command: "sudo rm /etc/x" }],
    ["Bash", { command: "rm -rf ~/Projects/web-app" }], ["Bash", { command: "cd .. && rm -r ../other" }],
    ["Bash", { command: "FOO=1 git push" }], ["Edit", { file_path: "/Users/m/.zshrc" }], ["Write", { file_path: "../web-app/x.js" }],
    ["mcp__claude_ai_Notion__notion-update-page", {}], ["mcp__plugin_slack_slack__slack_send_message", {}],
    ["mcp__notion-inbox__create_tickets", {}], ["ExitPlanMode", { plan: "p" }], ["AskUserQuestion", { questions: [] }],
  ]) assert.equal(ask(tool, input), true, `${tool} ${JSON.stringify(input)}`);
});

test("a held call says why", () => {
  assert.equal(decide("Bash", { command: "git push" }, { cwd }).reason, "sort de ta machine ou ne se défait pas");
  assert.equal(decide("Edit", { file_path: "/x" }, { cwd }).reason, "écrit hors du worktree");
});

test("its test browser opens and drives local pages on its own; another site, uploads and raw code ask", () => {
  const b = (action, input, page = null) => decide(`mcp__browser__browser_${action}`, input, { cwd, page });
  for (const url of ["http://localhost:3000/campaigns", "http://127.0.0.1:5173", "http://app.localhost/x", "https://acme.test/", "http://[::1]:3000/", "about:blank"]) {
    assert.ok(localUrl(url), url);
    assert.equal(b("navigate", { url }).ask, false, url);
  }
  for (const url of ["https://app.example.com", "https://localhost.evil.com", "file:///etc/passwd", "javascript:alert(1)", "nope"]) {
    assert.equal(b("navigate", { url }).ask, true, url);
  }
  assert.equal(b("tabs", { action: "new", url: "https://github.com" }).ask, true, "a new tab elsewhere asks too");
  const local = "http://localhost:3000/campaigns";
  for (const a of ["click", "type", "fill_form", "press_key", "select_option", "evaluate"]) assert.equal(b(a, {}, local).ask, false, `${a} on the local stack`);
  for (const a of ["type", "fill_form", "click", "press_key", "cookie_set"]) assert.equal(b(a, {}, "https://app.example.com/").ask, true, `${a} on a real site`);
  for (const a of ["take_screenshot", "snapshot", "console_messages"]) assert.equal(b(a, {}, "https://app.example.com/").ask, false, `${a} only reads`);
  for (const a of ["file_upload", "drop", "run_code_unsafe"]) assert.equal(b(a, {}, local).ask, true, `${a} never on its own`);
});

test("beyond the local stack: Alex's sites let it act on that exact host only; uploads, code and passwords never", () => {
  const sites = { autonomous: new Set(["app.example.com"]), logged: new Set(["crm.example.org"]) };
  const b = (action, input, page, s = sites) => decide(`mcp__browser__browser_${action}`, input, { cwd, page, sites: s });
  const page = "https://app.example.com/campaigns";
  for (const a of ["click", "type", "select_option", "evaluate", "press_key"]) {
    assert.equal(b(a, {}, page, {}).ask, true, `${a} asks with no decision`);
    assert.equal(b(a, {}, page).ask, false, `${a} free once autonomous`);
  }
  for (const other of ["https://eu.app.example.com/", "https://example.com/", "https://app.example.com.evil.io/", "https://crm.example.org/"]) {
    assert.equal(b("click", {}, other).ask, true, `${other}: not that exact host (a session is no autonomy)`);
  }
  assert.equal(b("file_upload", {}, page).ask, true, "an upload still asks");
  assert.equal(b("run_code_unsafe", {}, page).ask, true, "raw code still asks");
  assert.equal(b("navigate", { url: "https://crm.example.org/deals" }).ask, false, "a host logged into opens on its own");
  assert.equal(b("navigate", { url: "https://app.example.com/x" }).ask, false, "an autonomous host too");
  assert.equal(b("navigate", { url: "https://sub.crm.example.org/" }).ask, true, "a subdomain asks");
  const pw = b("type", { element: "Password textbox", ref: "e4", text: "x" }, page);
  assert.ok(pw.deny, "a password on a real site is refused, even autonomous");
  assert.match(pw.reason, /propose login/);
  assert.ok(b("fill_form", { fields: [{ name: "Mot de passe", type: "textbox", ref: "e1", value: "x" }] }, page).deny);
  assert.ok(!b("type", { element: "Password", ref: "e1" }, "http://localhost:3000/login").ask, "a test password on the local stack stays free");
  assert.equal(typesPassword("type", { element: "Search box" }), false);
});
