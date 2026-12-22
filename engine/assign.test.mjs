import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { assignPage, assigneeProp, openDb } from "../notion.mjs";
import { Engine } from "./engine.mjs";
import { repoServers } from "./assistant.mjs";
import { decide } from "./policy.mjs";
import { createFakeNotion } from "./fake-notion.mjs";
import { createStatuses } from "./notion-status.mjs";

const ME = "11111111-2222-3333-4444-555555555555";
const OUTSIDE = "https://www.notion.so/acme/Export-casse-0123456789abcdef0123456789abcdef";

test("the assignee property: Dev first, else the one named so, else the only people property", () => {
  const people = { type: "people", people: [] };
  assert.equal(assigneeProp({ Dev: people, Reporter: people }), "Dev");
  assert.equal(assigneeProp({ Assignee: people, Reporter: people }), "Assignee");
  assert.equal(assigneeProp({ Personne: people, Status: { type: "status" } }), "Personne");
  assert.equal(assigneeProp({ Reporter: people, QA: people }), null, "two people properties, none named so: ambiguous");
  assert.equal(assigneeProp({ Status: { type: "status" } }), null);
});

test("assignPage adds Alex next to the people already on it, once, and the snapshot follows", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "assign-")), "inbox.db"));
  db.prepare("INSERT INTO pages (id, snapshot) VALUES ('pg', ?)").run(JSON.stringify({ Dev: { type: "people", value: ["sacha"] } }));
  const writes = [];
  let dev = [{ id: "sacha" }];
  const notion = async (path, body, method) => {
    if (method === "PATCH") { writes.push(body); dev = body.properties.Dev.people; return {}; }
    return { properties: { Dev: { type: "people", people: dev }, Reporter: { type: "people", people: [] } } };
  };
  assert.deepEqual(await assignPage(db, notion, { pageId: "pg", userId: ME }), { prop: "Dev", changed: true });
  assert.deepEqual(writes, [{ properties: { Dev: { people: [{ id: "sacha" }, { id: ME }] } } }]);
  assert.deepEqual(JSON.parse(db.prepare("SELECT snapshot FROM pages").get().snapshot).Dev.value, ["sacha", ME]);
  assert.deepEqual(await assignPage(db, notion, { pageId: "pg", userId: ME.replaceAll("-", "") }), { prop: "Dev", changed: false }, "already on it: nothing written");
  assert.equal(writes.length, 1);
  const ambiguous = async () => ({ properties: { Reporter: { type: "people", people: [] }, QA: { type: "people", people: [] } } });
  await assert.rejects(assignPage(db, ambiguous, { pageId: "pg", userId: ME }), /ambiguë \(Reporter, QA\)/);
});

// An engine on a fake Notion, with one ticket in the inbox (#topic) and the user's assistant conversation.
const setup = ({ fail = null } = {}) => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "assign-")), "inbox.db"));
  process.env.ASSISTANT_CWD = mkdtempSync(join(tmpdir(), "assistant-"));
  process.env.NOTION_USER_ID = ME;
  const topic = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('pg', 'Bug export', 'u', 'new_ticket', '', 'new', 'x', 'x') RETURNING id`).get().id;
  db.prepare("INSERT INTO pages (id, snapshot) VALUES ('pg', ?)").run(JSON.stringify({ Status: { type: "status", value: "Not started" } }));
  const notion = createFakeNotion({ db, log: () => {}, fail });
  const engine = new Engine({
    db, statuses: createStatuses({ db, notion }),
    query: ({ prompt }) => (async function* () { for await (const _ of prompt) yield { type: "result", subtype: "success" }; })(),
    worktree: async (id) => `/wt/${id}`, prompt: async (id, kind) => `${kind} #${id}`, script: async () => {},
  });
  return { db, topic, notion, engine, assistant: engine.assistant() };
};

test("an assistant card assigns Alex, adopts a ticket from its Notion link, then starts a pilot on both and links it", async () => {
  const { db, topic, notion, engine, assistant } = setup();
  const { proposal_id: card } = engine.propose(assistant, { reason: "Même cause", actions: [
    { op: "assign", topic_id: topic },
    { op: "assign", url: OUTSIDE, title: "Export cassé" },
    { op: "pilot", title: "Exports", text: "Un seul agent si même cause" },
  ] });
  assert.equal(db.prepare("SELECT count(*) AS n FROM topics").get().n, 1, "nothing changes before Alex applies");
  assert.equal(notion.writes.length, 0);

  await engine.answerProposal(assistant, card, true);
  const adopted = db.prepare("SELECT id FROM topics WHERE replace(page_id, '-', '') = '0123456789abcdef0123456789abcdef'").get()?.id;
  assert.ok(adopted, "the ticket outside the inbox is in it now");
  assert.deepEqual(notion.writes.map((w) => w.body.properties.Dev.people), [[{ id: ME }], [{ id: ME }]], "Alex on both, through Dev");

  const started = engine.events(assistant).find((e) => e.type === "pilot_started").data;
  assert.equal(started.name, "Exports");
  assert.deepEqual(engine.queue(started.id).map((i) => i.topic_id), [topic, adopted]);
  assert.equal(engine.events(started.id).find((e) => e.type === "user").data.text, "Un seul agent si même cause");
  assert.match(engine.answered(assistant), /\(Alex a appliqué ta proposition « Même cause ».\)\n\(Pilote « Exports » lancé : agent \d+.\)/);
});

test("a known ticket's link names its topic; a pilot needs a name, an instruction and tickets", () => {
  const { db, topic, engine, assistant } = setup();
  db.prepare("UPDATE topics SET page_id = '0123456789abcdef0123456789abcdef' WHERE id = ?").run(topic);
  engine.propose(assistant, { reason: "x", actions: [{ op: "assign", url: OUTSIDE }] });
  assert.deepEqual(engine.events(assistant).find((e) => e.type === "proposal").data.actions, [{ topic_id: topic, title: "Bug export", op: "assign" }]);
  assert.throws(() => engine.propose(assistant, { reason: "x", actions: [{ op: "assign", url: "pas un lien" }] }), /Notion link/);
  assert.throws(() => engine.propose(assistant, { reason: "x", actions: [{ op: "pilot", topic_ids: [topic], text: "go" }] }), /pilot's name/);
  assert.throws(() => engine.propose(assistant, { reason: "x", actions: [{ op: "pilot", title: "P", text: "go" }] }), /topic_ids = its tickets/);
  assert.throws(() => engine.propose(assistant, { reason: "x", actions: [{ op: "pilot", title: "P", text: "go", topic_ids: [999] }] }), /no topic 999/);
  const fix = engine.db.prepare(`INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at, status_at)
    VALUES (?, 'fix', 's', 'engine', '/', 'input', 'x', 'x') RETURNING id`).get(topic).id;
  assert.throws(() => engine.propose(fix, { reason: "x", actions: [{ op: "assign" }] }), /unknown op assign/, "only the assistant assigns");
});

test("Notion failing: the assign is said in the conversation, no pilot starts, the app hears the failure", async () => {
  const { db, topic, engine, assistant } = setup({ fail: "Notion down" });
  const { proposal_id: card } = engine.propose(assistant, { reason: "x", actions: [{ op: "assign", topic_id: topic }, { op: "pilot", title: "P", text: "go" }] });
  await assert.rejects(engine.answerProposal(assistant, card, true), /Échec : #\d+/);
  const errors = engine.events(assistant).filter((e) => e.type === "error").map((e) => e.data.message);
  assert.deepEqual(errors, [`Assigner #${topic} : Notion down`, "Pilote « P » pas lancé : l'assignation a échoué"]);
  assert.equal(db.prepare("SELECT count(*) AS n FROM pilots").get().n, 0);
});

test("the assistant has Alex's tools and the repo's MCP servers; its Notion writes ask them, the inbox's moves stay cards", async () => {
  const { engine, assistant } = setup();
  const seen = [];
  engine.query = ({ prompt, options }) => (async function* () { seen.push(options); for await (const _ of prompt) yield { type: "result", subtype: "success" }; })();
  engine.send(assistant, "assigne-moi #1");
  await new Promise((r) => setTimeout(r, 20));
  const denied = seen[0].disallowedTools;
  assert.ok(!denied.includes("Bash") && denied.includes("mcp__notion-inbox__update_topic"));
  assert.equal(decide("mcp__notion__notion-update-page", {}).ask, true, "a Notion write waits for Alex");
  assert.equal(decide("mcp__notion__notion-fetch", {}).ask, false);
  assert.equal(decide("Bash", { command: "gh api -X POST repos/a/b/pulls/1/requested_reviewers" }, { cwd: "/tmp/x" }).ask, true);
});

test("repoServers: the MCP servers Alex set for the repo, nothing when the file or the repo is missing", () => {
  const dir = mkdtempSync(join(tmpdir(), "claude-json-"));
  const file = join(dir, ".claude.json");
  writeFileSync(file, JSON.stringify({ projects: { "/r": { mcpServers: { notion: { type: "http", url: "u" } } } } }));
  assert.deepEqual(repoServers("/r", file), { notion: { type: "http", url: "u" } });
  assert.deepEqual(repoServers("/other", file), {});
  assert.deepEqual(repoServers("/r", join(dir, "none.json")), {});
});

test("a conversation begun under older rules gets today's once, with Alex's next message; a new one never", async () => {
  const { db, engine, assistant } = setup();
  const sent = [];
  engine.query = ({ prompt }) => (async function* () { for await (const m of prompt) { sent.push(m.message.content); yield { type: "result", subtype: "success" }; } })();
  const turn = async (id, text) => { const n = sent.length; engine.send(id, text); for (let i = 0; i < 100 && sent.length === n; i++) await new Promise((r) => setTimeout(r, 2)); };
  await turn(assistant, "bonjour");
  await turn(assistant, "et ensuite ?");
  assert.equal(sent.filter((c) => c.includes("Tes consignes ont changé")).length, 0, "begun with today's rules: nothing more");

  const old = engine.assistant(null, { fresh: true });
  db.prepare("UPDATE agent_events SET data = ? WHERE agent_id = ? AND type = 'context'").run(JSON.stringify({ text: "Tu ne changes jamais rien toi-même.\n\nMessage de Alex : " }), old);
  engine.emit(old, "user", { text: "salut" }); // its first turn, before today's rules
  await turn(old, "assigne-moi #1 et lance un pilote");
  assert.match(sent.at(-1), /^\[Tes consignes ont changé[^\n]*\n\nTu es l'assistant de Alex[\s\S]*assign \(m'assigner[\s\S]*Message de Alex : assigne-moi #1 et lance un pilote$/);
  await turn(old, "merci");
  assert.equal(sent.at(-1), "merci", "said once");
  assert.equal(engine.events(old).filter((e) => e.type === "rules").length, 1);

  const empty = engine.assistant(null, { fresh: true });
  db.prepare("UPDATE agent_events SET data = ? WHERE agent_id = ? AND type = 'context'").run(JSON.stringify({ text: "Tu ne changes jamais rien toi-même.\n\nMessage de Alex : " }), empty);
  await turn(empty, "assigne-moi #1");
  assert.match(sent.at(-1), /^Tu es l'assistant de Alex[\s\S]*Message de Alex : assigne-moi #1$/, "an empty one made earlier starts with today's rules");
});

test("Notion's refusals say what to change: the integration's Update content, or the base to share", async () => {
  const { topic, engine, assistant } = setup({ fail: 'Notion pages/pg: 403 {"object":"error","status":403,"code":"restricted_resource","message":"Insufficient permissions for this endpoint."}' });
  const { proposal_id: card } = engine.propose(assistant, { reason: "x", actions: [{ op: "assign", topic_id: topic }] });
  await assert.rejects(engine.answerProposal(assistant, card, true));
  assert.match(engine.events(assistant).find((e) => e.type === "error").data.message, /Update content/);
  const hidden = setup({ fail: 'Notion pages/41dd: 404 {"object":"error","status":404,"code":"object_not_found","message":"Could not find page"}' });
  const { proposal_id: c2 } = hidden.engine.propose(hidden.assistant, { reason: "x", actions: [{ op: "assign", url: OUTSIDE }] });
  await assert.rejects(hidden.engine.answerProposal(hidden.assistant, c2, true));
  assert.match(hidden.engine.events(hidden.assistant).find((e) => e.type === "error").data.message, /partage sa base/);
});
