import assert from "node:assert/strict";
import { test } from "node:test";
import { DatabaseSync } from "node:sqlite";
import { ruleFor, covers, createMemories, instructionIn, scopeFor } from "./memory.mjs";
import { decide } from "./policy.mjs";

const cwd = "/wt/ticket-12";
const bash = (command) => ({ command });

test("a push to the ticket's branch can be learnt, never a force push nor one to main", () => {
  assert.deepEqual(ruleFor("Bash", bash("git push -u origin fix/12-export"), { cwd })?.rule, { tool: "Bash", prefix: "git push" });
  for (const c of ["git push --force origin fix/12", "git push -f", "git push origin main", "git push origin HEAD:master",
    "git push origin +fix/12", "git push --delete origin fix/12", "gh pr merge 12", "sudo ls", "rm -rf ~/x", "curl -X POST https://x"]) {
    assert.equal(ruleFor("Bash", bash(c), { cwd }), null, c);
  }
});

test("a rule covers only its own kind, and a never stays held even under it", () => {
  const rule = ruleFor("Bash", bash("git push origin fix/12"), { cwd }).rule;
  assert.ok(covers(rule, "Bash", bash("npm test && git push origin fix/13"), { cwd }));
  assert.ok(!covers(rule, "Bash", bash("git push --force origin fix/13"), { cwd }));
  assert.ok(!covers(rule, "Bash", bash("git push origin fix/13 && gh pr create --fill"), { cwd }), "another held kind in the chain");
  assert.ok(!covers(rule, "Bash", bash("git status"), { cwd }), "nothing held: nothing to cover");
  const edit = ruleFor("Bash", bash("gh pr edit 12 --body x"), { cwd }).rule;
  assert.deepEqual(edit, { tool: "Bash", prefix: "gh pr edit" });
  assert.ok(!covers(edit, "Bash", bash("gh pr create --fill"), { cwd }));
});

test("service writes: Chrome can be learnt, Notion, Slack and mail never", () => {
  assert.deepEqual(ruleFor("mcp__claude-in-chrome__upload_image", {})?.rule, { tool: "mcp__claude-in-chrome__upload_image" });
  assert.equal(ruleFor("mcp__claude_ai_Notion__notion-update-page", {}), null);
  assert.equal(ruleFor("mcp__plugin_slack_slack__slack_send_message", {}), null);
  assert.equal(ruleFor("ExitPlanMode", {}), null, "a plan is always Alex's to read");
  assert.equal(decide("mcp__claude-in-chrome__tabs_create_mcp", {}).ask, true, "Alex's own Chrome: always their yes");
});

test("remembered once, used and counted, forgotten for good", () => {
  const db = new DatabaseSync(":memory:");
  const mem = createMemories(db);
  const id = mem.remember("Bash", bash("git push origin fix/12"), { cwd }, "agent 3, r1");
  assert.equal(mem.remember("Bash", bash("git push origin fix/99"), { cwd }), id, "the same rule is one memory");
  assert.equal(mem.match("Bash", bash("git push origin fix/14"), { cwd })?.id, id);
  assert.equal(mem.list()[0].uses, 1);
  assert.equal(mem.match("Bash", bash("git push --force"), { cwd }), null);
  assert.throws(() => mem.remember("Bash", bash("git push --force"), { cwd }), /ne s’apprend pas/);
  mem.forget(id);
  assert.equal(mem.match("Bash", bash("git push origin fix/14"), { cwd }), null);
  assert.equal(mem.list().length, 0);
});

test("a rule said in passing is offered, a question or a plain message is not", () => {
  assert.equal(instructionIn("Lance toujours la stack sur 55001 avant les captures"), "Lance toujours la stack sur 55001 avant les captures");
  assert.equal(instructionIn("ne touche plus au statut Notion"), "ne touche plus au statut Notion");
  assert.equal(instructionIn("tu peux toujours relancer la CI ?"), null);
  assert.equal(instructionIn("go"), null);
  assert.equal(instructionIn("From now on run the stack on 55001 before screenshots"), "From now on run the stack on 55001 before screenshots", "in English too");
  assert.equal(instructionIn("don't touch the Notion status anymore"), "don't touch the Notion status anymore");
  assert.equal(instructionIn("can you always rerun the CI?"), null, "a question is no rule, in either language");
  assert.equal(instructionIn("corrige le test et pousse"), null);
  assert.equal(scopeFor("fix"), "agent:fix");
  assert.equal(scopeFor("pilot"), "global");
});

test("instructions kept go to the agents of their kind, the newest first, within a budget", () => {
  const db = new DatabaseSync(":memory:");
  const mem = createMemories(db);
  mem.instruct("Stack sur 55001", "agent:fix");
  assert.equal(mem.instruct("Stack sur 55001", "agent:fix"), mem.list()[0].id, "the same words are one memory");
  mem.instruct("Jamais de merge", "global");
  mem.instruct("Lis tout le journal", "agent:analyse");
  assert.deepEqual(mem.instructions("fix"), ["Jamais de merge", "Stack sur 55001"]);
  assert.deepEqual(mem.instructions("analyse"), ["Lis tout le journal", "Jamais de merge"]);
  mem.instruct("x".repeat(1490), "global");
  assert.deepEqual(mem.instructions("fix").map((t) => t.length), [1490], "past the budget the older ones wait");
});
