import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { createSdkMcpServer, tool } from "@anthropic-ai/claude-agent-sdk";
import { openDb, recordTopic, syncTopicStatus } from "../notion.mjs";
import { createWorld, fill, notionChange, pickTurn, scriptedQuery } from "./demo.mjs";
import { Engine } from "./engine.mjs";
import { createPrWatch } from "./prs.mjs";
import { agentTools } from "./server.mjs";

const until = async (cond) => {
  for (let i = 0; i < 400 && !cond(); i++) await new Promise((r) => setTimeout(r, 5));
  assert.ok(cond(), "condition never held");
};

const setup = (script, { world = null } = {}) => {
  const dir = mkdtempSync(join(tmpdir(), "demo-"));
  const db = openDb(join(dir, "inbox.db"));
  const topic = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p', 'Export CSV coupe les accents', 'https://notion.example/p', 'assigned', '', 'triaged', 'x', 'x') RETURNING id`).get().id;
  writeFileSync(join(dir, "shot.png"), Buffer.from("89504e470d0a1a0a", "hex"));
  const query = scriptedQuery(script(topic), { base: dir, speed: 0, world,
    agentOf: (id) => db.prepare("SELECT kind, topic_id FROM agents WHERE id = ?").get(id) });
  return { db, topic, dir, query };
};

test("a scripted agent plays its timeline in order, through the engine's real policy and its real propose tool", async () => {
  const { db, topic, query } = setup((t) => ({ agents: [{ kind: "fix", topic: t, turns: [{ steps: [
    { say: "Je lis l'export." },
    { tool: "Read", input: { file_path: "src/export/csv.ts" }, result: "export const toCsv = …" },
    { tool: "Bash", input: { command: "npm test" }, result: "12 passing" },
    { tool: "mcp__crew__propose", input: { reason: "Vérifier l'export", actions: [{ op: "verify", title: "Export", text: "Ouvrir /notes\nExporter" }] } },
    { say: "**Fait** : export corrigé.\n**En cours** : rien.\n**Suite** : vérifier dans le navigateur." },
  ] }] }] }));
  const engine = new Engine({ db, query, worktree: async (id) => `/wt/ticket-${id}`, prompt: async () => "/ticket x",
    agentServer: await agentTools({ createSdkMcpServer, tool }), rules: {} });
  const id = await engine.start({ topicId: topic, kind: "fix" });
  await until(() => engine.events(id).some((e) => e.type === "result"));

  const events = engine.events(id);
  assert.deepEqual(events.filter((e) => ["text", "tool", "tool_result", "proposal", "result"].includes(e.type)).map((e) => e.type === "tool" ? e.data.name : e.type),
    ["text", "Read", "tool_result", "Bash", "tool_result", "mcp__crew__propose", "proposal", "tool_result", "text", "result"]);
  assert.equal(events.find((e) => e.type === "user").data.text, "/ticket x", "no rule after the kickoff when the demo drops them");
  const card = engine.list()[0].proposals[0];
  assert.equal(card.actions[0].op, "verify");
  assert.equal(card.actions[0].topic_id, topic, "the card is on the agent's own ticket");
  assert.equal(engine.list()[0].suite, "vérifier dans le navigateur.");
  assert.equal(db.prepare("SELECT status FROM agents WHERE id = ?").get(id).status, "input");
});

test("a later turn is picked by the message it answers, and a held call waits for Alex as with the real model", async () => {
  const { db, topic, query } = setup((t) => ({ agents: [{ kind: "fix", topic: t, turns: [
    { steps: [{ say: "Prêt." }] },
    { on: "CI de #\\d+ est rouge", steps: [{ tool: "Bash", input: { command: "git push" }, result: "pushed" }, { say: "Poussé." }] },
  ] }] }));
  const engine = new Engine({ db, query, worktree: async (id) => `/wt/ticket-${id}`, prompt: async () => "/ticket x" });
  const id = await engine.start({ topicId: topic, kind: "fix" });
  await until(() => engine.events(id).some((e) => e.type === "result"));
  engine.send(id, "La CI de #12 est rouge sur abc1234 : isole le test.", { from: "crew" });
  await until(() => engine.list()[0].pending.length === 1);
  engine.answer(id, engine.list()[0].pending[0], { allow: true });
  await until(() => engine.events(id).filter((e) => e.type === "result").length === 2);
  assert.deepEqual(engine.events(id).filter((e) => e.type === "text").map((e) => e.data.text), ["Prêt.", "Poussé."]);
});

test("a screenshot step reaches the transcript as a file of the agent's browser output", async () => {
  const { db, topic, dir, query } = setup((t) => ({ agents: [{ kind: "fix", topic: t, turns: [{ steps: [
    { tool: "mcp__browser__browser_take_screenshot", input: {}, result: "- Page URL: http://localhost:5173/notes", image: "shot.png" },
  ] }] }] }));
  const out = join(dir, "out");
  const engine = new Engine({ db, query, worktree: async (id) => `/wt/ticket-${id}`, prompt: async () => "/ticket x",
    browserServer: () => ({ type: "stdio", command: "none", args: ["--output-dir", out] }) });
  const id = await engine.start({ topicId: topic, kind: "fix" });
  await until(() => engine.events(id).some((e) => e.type === "result"));
  const shot = engine.events(id).find((e) => e.type === "tool_result").data.images;
  assert.equal(shot.length, 1);
  assert.ok(shot[0].startsWith(out));
});

test("a scripted red CI goes through the real PR watch to the ticket's agent", async () => {
  const url = "https://github.example/tidy/app/pull/12";
  const world = createWorld({ [url]: { state: "OPEN", statusCheckRollup: [{ conclusion: "SUCCESS" }], headRefOid: "aaa" } });
  const { db, topic, query } = setup((t) => ({ agents: [{ kind: "fix", topic: t, turns: [{ steps: [{ say: "PR ouverte." }] },
    { on: "rouge", steps: [{ say: "Le test d'export échoue." }] }] }] }), { world });
  const engine = new Engine({ db, query, worktree: async (id) => `/wt/ticket-${id}`, prompt: async () => "/ticket x" });
  const id = await engine.start({ topicId: topic, kind: "fix" });
  await until(() => engine.events(id).some((e) => e.type === "result"));
  db.prepare("INSERT INTO prs (url, number, topic_id, agent_id, created_at, state) VALUES (?, 12, ?, ?, 'x', 'open')").run(url, topic, id);
  world.bind(createPrWatch({ db, read: world.read, onRed: (pr) => engine.ciRed(pr) }));
  await world.github({ url, statusCheckRollup: [{ conclusion: "FAILURE" }], headRefOid: "bbb" });
  await until(() => engine.events(id).filter((e) => e.type === "result").length === 2);
  assert.match(engine.events(id).find((e) => e.data.from === "crew").data.text, /La CI de #12 est rouge sur bbb/);
  assert.equal(db.prepare("SELECT checks FROM prs WHERE url = ?").get(url).checks, "fail");
});

test("placeholders take earlier results, and turns without a matching on play in order", () => {
  assert.deepEqual(fill({ agent_id: "{{a.agent_id}}", text: "agent {{a.agent_id}} sur #{{topic}}" }, { a: { agent_id: 7 }, topic: 3 }),
    { agent_id: 7, text: "agent 7 sur #3" });
  const turns = [{ steps: [] }, { on: "sur #5", steps: [] }, { steps: [] }];
  assert.equal(pickTurn(turns, new Set(), "go").i, 0);
  assert.equal(pickTurn(turns, new Set([0]), "[Agent 9 sur #5 « x »]").i, 1);
  assert.equal(pickTurn(turns, new Set([0, 1, 2]), "encore"), null);
});

test("a scripted Notion change lands as the poller stores it: status column, snapshot, an unread event in the log", () => {
  const { db, topic } = setup(() => ({}));
  db.prepare("UPDATE topics SET notion_status = 'In review', seen_at = 'x' WHERE id = ?").run(topic);
  db.prepare("INSERT INTO pages (id, snapshot) VALUES ('p', ?)").run(JSON.stringify({ Status: { type: "status", value: "In review" }, Dev: { type: "people", value: ["u"] } }));
  notionChange(db, { page: "p", status: "Ready for prod", event: { kind: "status", detail: "In review → Ready for prod" } },
    { recordTopic, syncTopicStatus, now: "2026-12-18T10:00:00.000Z" });
  const t = db.prepare("SELECT notion_status, last_kind, event_at, log FROM topics WHERE id = ?").get(topic);
  assert.equal(t.notion_status, "Ready for prod");
  assert.equal(t.last_kind, "status");
  assert.equal(t.event_at, "2026-12-18T10:00:00.000Z");
  assert.match(t.log, /status: In review → Ready for prod$/);
  assert.deepEqual(JSON.parse(db.prepare("SELECT snapshot FROM pages WHERE id = 'p'").get().snapshot).Dev.value, ["u"], "the rest of the page kept");
});
