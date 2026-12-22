import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { openDb, setPageStatus } from "../notion.mjs";
import { Engine } from "./engine.mjs";
import { FAKE_DATABASES, createFakeNotion } from "./fake-notion.mjs";
import { createStatuses, effectiveRoles, forward, guessRoles, parseSchema, stage } from "./notion-status.mjs";
import { createPrWatch } from "./prs.mjs";

const opts = (names) => names.map((name) => ({ name, group: null }));

test("each status name seen in Alex's inbox gets its stage", () => {
  const expected = {
    before: ["Not started", "Backlog", "Next", "Ready", "To do", "Idea", "Not checked", "Drafting", "🧊 Backlog", ""],
    doing: ["Ongoing", "Coding", "In progress", "🔨 Coding"],
    held: ["Blocked"],
    review: ["Code review", "In review"],
    next_deploy: ["Fixed next deploy", "next deploy", "Released next deploy", "Fixed next extension deploy", "🚀 Fixed next deploy"],
    closed: ["Success", "Solved", "Rotten", "Will not do", "Released in beta", "Done"],
  };
  for (const [want, names] of Object.entries(expected)) for (const n of names) assert.equal(stage(n), want, n);
  // An unknown name: its Notion group decides.
  assert.equal(stage("Investigating", "In progress"), "doing");
  assert.equal(stage("Shipped to Mars", "Complete"), "closed");
  assert.equal(stage("Someday", "To-do"), "before");
});

test("roles are guessed from each database's own names, most specific first", () => {
  assert.deepEqual(guessRoles(opts(["Not started", "Ongoing", "Code review", "Fixed next deploy", "Success"])),
    { doing: "Ongoing", review: "Code review", next_deploy: "Fixed next deploy" });
  assert.deepEqual(guessRoles(opts(["Next", "Ready", "Coding", "In review", "Released next deploy", "Released in beta"])),
    { doing: "Coding", review: "In review", next_deploy: "Released next deploy" });
  assert.deepEqual(guessRoles(opts(["Idea", "In progress", "Blocked", "Fixed next extension deploy", "Solved"])),
    { doing: "In progress", review: null, next_deploy: "Fixed next extension deploy" });
  // Both: Coding over Ongoing, the plain next deploy over the extension's.
  assert.deepEqual(guessRoles(opts(["Ongoing", "Coding", "Fixed next extension deploy", "Fixed next deploy"])),
    { doing: "Coding", review: null, next_deploy: "Fixed next deploy" });
  assert.deepEqual(guessRoles(opts(["Backlog", "Rotten", "Will not do"])), { doing: null, review: null, next_deploy: null });
  assert.equal(guessRoles(opts(["🔨 Coding"])).doing, "🔨 Coding", "the exact name, emoji kept, is what gets written");
});

test("Alex's override wins, empty means none, an unknown name keeps the guess", () => {
  const o = opts(["Ongoing", "Code review", "Fixed next deploy"]);
  assert.deepEqual(effectiveRoles(o, { review: "", next_deploy: "Ongoing" }), { doing: "Ongoing", review: null, next_deploy: "Ongoing" });
  assert.deepEqual(effectiveRoles(o, { doing: "Gone" }), { doing: "Ongoing", review: "Code review", next_deploy: "Fixed next deploy" });
});

test("never backwards: a status only moves to a later stage", () => {
  const s = { options: opts(["Not started", "Ongoing", "Code review", "Fixed next deploy", "Success", "Blocked"]), roles: { doing: "Ongoing", review: "Code review", next_deploy: "Fixed next deploy" } };
  assert.ok(forward(null, "doing", s));
  assert.ok(forward("Not started", "doing", s));
  assert.ok(!forward("Ongoing", "doing", s));
  assert.ok(!forward("Blocked", "doing", s));
  assert.ok(forward("Blocked", "review", s));
  assert.ok(!forward("Code review", "doing", s));
  assert.ok(forward("Code review", "next_deploy", s));
  assert.ok(!forward("Fixed next deploy", "review", s));
  assert.ok(!forward("Success", "next_deploy", s));
});

test("the status property: type status first (Status before others), else a select named so", () => {
  const status = parseSchema("d", { title: [{ plain_text: "Bugs" }], properties: {
    Priority: { type: "select", select: { options: [{ id: "p", name: "P1" }] } },
    Stage: { type: "status", status: { options: [{ id: "a", name: "A" }], groups: [] } },
    Status: { type: "status", status: { options: [{ id: "x", name: "Coding" }], groups: [{ name: "In progress", option_ids: ["x"] }] } },
  } });
  assert.deepEqual(status, { id: "d", title: "Bugs", prop: "Status", type: "status", options: [{ name: "Coding", group: "In progress" }] });
  const select = parseSchema("e", { title: [], properties: { Statut: { type: "select", select: { options: [{ id: "s", name: "Ongoing" }] } } } });
  assert.deepEqual(select, { id: "e", title: "e", prop: "Statut", type: "select", options: [{ name: "Ongoing", group: null }] });
  assert.equal(parseSchema("f", { properties: { Name: { type: "title" } } }).prop, null);
});

// The databases as Notion has them (2026-12-22): a dev status beside a product one, or an unused one, by name.
const prop = (type, names) => ({ type, [type]: { options: names.map((name, i) => ({ id: String(i), name })), ...(type === "status" ? { groups: [] } : {}) } });
const REAL = {
  "Feature feedback": { want: "Status", properties: {
    Status: prop("status", ["Not checked", "next deploy", "Test not passed", "In progress", "In code review", "To verify", "Already reported", "Will not do", "For future versions", "Solved"]),
    "État": prop("status", ["Pas commencé", "En cours", "Terminé"]),
    "Design Status": prop("status", ["Not started", "In progress", "Rejected", "Done"]),
    Lifecycle: prop("select", ["Delivered next deploy", "👇 Identified", "⏰ To discover", "🔍 Discovering", "🚚 Delivering", "🏁 Beta", "💚 Success", "❌ Failed"]),
  } },
  Stories: { want: "Lifecycle", properties: {
    "Action taken status": prop("select", ["Fixed", "Answered"]),
    Status: prop("select", ["💡 Idea", "🔄 Coding", "🔍 Code review", "➡️ Released next deploy", "✅ Released"]),
    "Design Status": prop("status", ["Not started", "In progress", "Done"]),
    Lifecycle: prop("select", ["🍅 Rotten", "🥊 Backlog", "🔨 Ongoing", "☑️ To verify", "💻 In Code Review", "⏳ Fixed next deploy", "✅ Success"]),
  } },
  "Product Roadmap": { want: "Status", properties: {
    "Design Status": prop("status", ["Not started", "In progress", "Done"]),
    "QA Status": prop("status", ["Not started", "Test spec review in progress", "Done"]),
    Status: prop("select", ["💡 Idea", "🔄 Coding", "🧪 Testing", "🔍 Code review", "➡️ Released next deploy", "✅ Released"]),
  } },
  "Squad errors": { want: "Lifecycle", properties: { Lifecycle: prop("select", ["To handle", "In progress", "In code review", "Fixed next deploy", "Done", "Rotten"]) } },
};

test("the status property is the one carrying the dev's workflow, in every watched database", () => {
  for (const [title, { want, properties }] of Object.entries(REAL)) {
    const s = parseSchema("d", { title: [{ plain_text: title }], properties });
    assert.equal(s.prop, want, title);
    assert.ok(Object.values(guessRoles(s.options)).every(Boolean), `${title}: doing, review and next deploy all found`);
  }
});

test("a schema cached by an older parseSchema is read again, not kept for its day", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "ni-")), "t.db"));
  db.prepare("INSERT INTO meta (k, v) VALUES ('notion.db.ff', ?)").run(JSON.stringify({ id: "ff", title: "Feature feedback", prop: "Lifecycle", type: "select", options: [], at: Date.now() }));
  let reads = 0;
  const statuses = createStatuses({ db, notion: async () => { reads++; return { title: [{ plain_text: "Feature feedback" }], properties: REAL["Feature feedback"].properties }; } });
  assert.equal((await statuses.schema("ff")).prop, "Status");
  assert.equal((await statuses.schema("ff")).prop, "Status");
  assert.equal(reads, 1);
});

test("setPageStatus sends the property's own shape, then the topic and snapshot show it", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "status-")), "inbox.db"));
  db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at) VALUES ('pg', 't', 'u', 'assigned', '', 'triaged', 'x', 'x')`).run();
  db.prepare("INSERT INTO pages (id, snapshot) VALUES ('pg', ?)").run(JSON.stringify({ Status: { type: "status", value: "Ongoing" } }));
  const calls = [];
  const notion = async (...a) => { calls.push(a); return {}; };
  await setPageStatus(db, notion, { pageId: "pg", prop: "Status", type: "status", name: "Fixed next deploy" });
  await setPageStatus(db, notion, { pageId: "pg", prop: "Statut", type: "select", name: "Done" });
  assert.deepEqual(calls, [
    ["pages/pg", { properties: { Status: { status: { name: "Fixed next deploy" } } } }, "PATCH"],
    ["pages/pg", { properties: { Statut: { select: { name: "Done" } } } }, "PATCH"],
  ]);
  assert.deepEqual({ ...db.prepare("SELECT notion_status, notion_closed FROM topics").get() }, { notion_status: "Done", notion_closed: 1 });
  assert.equal(JSON.parse(db.prepare("SELECT snapshot FROM pages").get().snapshot).Status.value, "Fixed next deploy");
  await assert.rejects(setPageStatus(db, notion, { pageId: "pg", prop: "Tags", type: "multi_select", name: "x" }), /not a status/);
});

// An engine on a fake Notion: topic 1 in Bugs (Ongoing / Code review / Fixed next deploy), with its page snapshot.
const setup = ({ status = "Not started", database = "fakebugs", fail = null } = {}) => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "status-")), "inbox.db"));
  process.env.ASSISTANT_CWD = mkdtempSync(join(tmpdir(), "assistant-"));
  const topic = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('pg', 'Bug export', 'u', 'assigned', '', 'triaged', 'x', 'x') RETURNING id`).get().id;
  db.prepare("INSERT INTO pages (id, snapshot) VALUES ('pg', ?)").run(JSON.stringify({ Status: { type: "status", value: status } }));
  const notion = createFakeNotion({ db, pages: { pg: database }, log: () => {}, fail });
  const statuses = createStatuses({ db, notion, watched: () => ["fakebugs"] });
  const events = [];
  const engine = new Engine({
    db, statuses,
    query: ({ prompt }) => (async function* () { for await (const _ of prompt) yield { type: "result", subtype: "success" }; })(),
    worktree: async (id) => `/wt/${id}`, prompt: async (id, kind) => `${kind} #${id}`, script: async () => {}, onEvent: (e) => events.push(e),
  });
  const cards = () => db.prepare("SELECT agent_id, data FROM agent_events WHERE type = 'proposal'").all().map((r) => ({ agent: r.agent_id, ...JSON.parse(r.data) }));
  return { db, topic, notion, statuses, engine, events, cards };
};

test("a fix Alex launches moves the ticket to its doing status at once; an analyse or a pilot's child does not", async () => {
  const { db, topic, notion, engine } = setup();
  await engine.start({ topicId: topic, kind: "analyse" });
  assert.equal(notion.writes.length, 0);
  const id = await engine.start({ topicId: topic, kind: "fix" });
  assert.equal(await engine.notionDoing, "Ongoing");
  assert.deepEqual(notion.writes, [{ path: "pages/pg", body: { properties: { Status: { status: { name: "Ongoing" } } } } }]);
  assert.equal(db.prepare("SELECT notion_status FROM topics WHERE id = ?").get(topic).notion_status, "Ongoing");
  assert.deepEqual(engine.events(id).find((e) => e.type === "notion").data, { topic_id: topic, status: "Ongoing", from: "Not started" });
  // Already in progress: a second fix writes nothing.
  await engine.start({ topicId: topic, kind: "fix" });
  assert.equal(await engine.notionDoing, null);
  assert.equal(notion.writes.length, 1);
  // A pilot's child: the pilot's launch, not the user's.
  const child = setup();
  const pilot = child.db.prepare(`INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at) VALUES (NULL, 'pilot', 's', 'engine', '', 'input', 'x') RETURNING id`).get().id;
  child.db.prepare("INSERT INTO pilots (agent_id, name, paused) VALUES (?, 'file', 1)").run(pilot);
  child.engine.notionDoing = undefined;
  await child.engine.start({ topicId: child.topic, kind: "fix", parentId: pilot });
  assert.equal(child.engine.notionDoing, undefined);
  assert.equal(child.notion.writes.length, 0);
});

test("a fix on a ticket past doing (review, next deploy, closed) never moves it back", async () => {
  for (const status of ["Code review", "Fixed next deploy", "Success", "Blocked"]) {
    const { topic, notion, engine } = setup({ status });
    await engine.start({ topicId: topic, kind: "fix" });
    assert.equal(await engine.notionDoing, null, status);
    assert.equal(notion.writes.length, 0, status);
  }
});

test("doing set to none: a fix moves nothing; Notion failing is said in the agent, the fix still runs", async () => {
  const none = setup();
  await none.statuses.setRoles("fakebugs", { doing: "" });
  await none.engine.start({ topicId: none.topic, kind: "fix" });
  assert.equal(await none.engine.notionDoing, null);
  assert.equal(none.notion.writes.length, 0);
  assert.equal(none.engine.events(none.engine.db.prepare("SELECT max(id) id FROM agents").get().id).filter((e) => e.type === "error").length, 0, "none is Alex's choice: not said");
  // No doing status recognized in the database: said in the agent, never a silent no-op.
  const gap = setup();
  const options = (await gap.statuses.schema("fakebugs")).options.map((o) => o.name);
  await gap.statuses.setRoles("fakebugs", { doing: null });
  gap.db.prepare("UPDATE meta SET v = json_set(v, '$.options', json(?)) WHERE k = 'notion.db.fakebugs'").run(JSON.stringify(options.filter((n) => n !== "Ongoing").map((name) => ({ name, group: null }))));
  const gapId = await gap.engine.start({ topicId: gap.topic, kind: "fix" });
  assert.equal(await gap.engine.notionDoing, null);
  assert.match(gap.engine.events(gapId).find((e) => e.type === "error").data.message, /aucun statut « en cours » reconnu dans « Status » de .*Réglages › Statuts Notion/);
  const down = setup({ fail: "Notion pages/pg: 403 restricted_resource" });
  const id = await down.engine.start({ topicId: down.topic, kind: "fix" });
  assert.equal(await down.engine.notionDoing, null);
  assert.match(down.engine.events(id).find((e) => e.type === "error").data.message, /^Statut Notion de #\d+ : .*403/);
  assert.notEqual(down.db.prepare("SELECT status FROM agents WHERE id = ?").get(id).status, "failed");
});

test("a PR opened: one card per PR to move the ticket to review, on the ticket's agent; none past review or when review is none", async () => {
  const { db, topic, engine, cards } = setup({ status: "Ongoing" });
  const agent = await engine.start({ topicId: topic, kind: "chat" });
  db.prepare("INSERT INTO prs (url, number, topic_id, agent_id, created_at) VALUES ('a', 12, ?, ?, 'x'), ('b', 13, ?, NULL, 'x')").run(topic, agent, topic);
  const gh = { a: { state: "OPEN" }, b: { state: "OPEN", isDraft: true } };
  const opened = [];
  const watch = createPrWatch({ db, read: async (url) => gh[url], onOpened: (pr) => opened.push(engine.prOpened(pr)) });
  await watch.tick();
  await watch.tick();
  await Promise.all(opened);
  assert.equal(cards().length, 1, "the draft PR waits, the open one is carded once");
  const [card] = cards();
  assert.equal(card.agent, agent);
  assert.equal(card.by, "engine");
  assert.equal(card.reason, `PR #12 ouverte : passer #${topic} en Code review ?`);
  assert.deepEqual(card.actions, [{ topic_id: topic, title: "Bug export", op: "notion_status", text: "Code review", when: "review" }]);
  // Out of draft: its own card.
  gh.b = { state: "OPEN" };
  await watch.tick();
  await Promise.all(opened);
  assert.equal(cards().length, 2);
  assert.equal(await engine.prOpened({ topic_id: topic, url: "b", number: 13 }), null, "never twice for a PR");

  const past = setup({ status: "Fixed next deploy" });
  assert.equal(await past.engine.prOpened({ topic_id: past.topic, url: "a", number: 1 }), null);
  const ext = setup({ status: "In progress", database: "fakeextension" }); // no review status in that base
  assert.equal(await ext.engine.prOpened({ topic_id: ext.topic, url: "a", number: 1 }), null);
  assert.equal(ext.cards().length + past.cards().length, 0);
});

test("all PRs merged: one card when the last one merges (next deploy + prod reminder), not before, not with one open", async () => {
  const { db, topic, engine, cards } = setup({ status: "Code review" });
  db.prepare("INSERT INTO meta (k, v) VALUES ('setting.prod.url', 'https://app.example.com/version')").run();
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'open'), ('b', 13, ?, 'x', 'open'), ('c', 14, ?, 'x', 'open')").run(topic, topic, topic);
  const gh = { a: { state: "MERGED" }, b: { state: "OPEN" }, c: { state: "CLOSED" } };
  const merged = [];
  const watch = createPrWatch({ db, read: async (url) => gh[url], onMerged: (pr) => merged.push(engine.mergedCard(pr)) });
  await watch.tick();
  await Promise.all(merged);
  assert.equal(cards().length, 0, "#13 still open");
  gh.b = { state: "MERGED" };
  await watch.tick();
  await watch.tick();
  await Promise.all(merged);
  assert.equal(cards().length, 1);
  const [card] = cards();
  assert.equal(card.agent, engine.currentAssistant(), "no agent on the ticket: the last used conversation");
  assert.equal(card.reason, `Toutes les PR de #${topic} sont mergées : passer #${topic} en Fixed next deploy ?`);
  assert.deepEqual(card.actions.map((a) => [a.op, a.text, a.when]), [
    ["notion_status", "Fixed next deploy", "next_deploy"], ["remind", "Vérifier en prod, puis clore le ticket", "prod"]]);
  assert.equal(await engine.mergedCard({ topic_id: topic, url: "b", number: 13 }), null, "once for this set of PRs");
});

test("all merged both PRs at once in one pass: the card comes once all are read", async () => {
  const { db, topic, engine, cards } = setup({ status: "Code review" });
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'open'), ('b', 13, ?, 'y', 'open')").run(topic, topic);
  const merged = [];
  await createPrWatch({ db, read: async () => ({ state: "MERGED" }), onMerged: (pr) => merged.push(engine.mergedCard(pr)) }).tick();
  await Promise.all(merged);
  assert.equal(cards().length, 1);
});

test("all merged without a next deploy to go to (none, already past, Notion down): the card closes the ticket in the inbox", async () => {
  const cases = [
    async (s) => s.statuses.setRoles("fakebugs", { next_deploy: "" }),
    null,
  ];
  for (const [i, prep] of cases.entries()) {
    const s = setup({ status: i === 1 ? "Success" : "Code review" });
    if (prep) await prep(s);
    s.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'merged')").run(s.topic);
    await s.engine.mergedCard({ topic_id: s.topic, url: "a", number: 12 });
    assert.deepEqual(s.cards().map((c) => [c.reason, c.actions.map((a) => a.op)]), [["PR #12 mergée : clore le ticket ?", ["done"]]]);
  }
  const down = setup({ fail: "Notion databases: 502" });
  down.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'merged')").run(down.topic);
  await down.engine.mergedCard({ topic_id: down.topic, url: "a", number: 12 });
  const agent = down.engine.currentAssistant();
  assert.match(down.engine.events(agent).find((e) => e.type === "error").data.message, /Statut Notion de #\d+ : .*502/);
  assert.deepEqual(down.cards().map((c) => c.actions.map((a) => a.op)), [["done"]]);
  // An ignored ticket: nothing.
  const ignored = setup({ status: "Code review" });
  ignored.db.prepare("UPDATE topics SET state = 'ignored'").run();
  ignored.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'merged')").run(ignored.topic);
  assert.equal(await ignored.engine.mergedCard({ topic_id: ignored.topic, url: "a", number: 12 }), null);
});

test("all merged on a ticket Alex already closed in the inbox: the Notion move alone, nothing once Notion is past it", async () => {
  // DS-194: closed from its agent's card a minute before the merge was read, the ticket stayed in Notion's Not checked.
  const done = setup({ status: "Code review" });
  done.db.prepare("UPDATE topics SET state = 'done'").run();
  done.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'merged')").run(done.topic);
  await done.engine.mergedCard({ topic_id: done.topic, url: "a", number: 12 });
  assert.deepEqual(done.cards().map((c) => c.actions.map((a) => [a.op, a.text])), [[["notion_status", "Fixed next deploy"]]]);
  const past = setup({ status: "Success" });
  past.db.prepare("UPDATE topics SET state = 'done'").run();
  past.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'merged')").run(past.topic);
  assert.equal(await past.engine.mergedCard({ topic_id: past.topic, url: "a", number: 12 }), null);
  assert.equal(past.cards().length, 0);
});

test("all merged: no reminder over one Alex set, nor without a production URL", async () => {
  const s = setup({ status: "Code review" });
  s.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'merged')").run(s.topic);
  s.db.prepare("INSERT INTO reminders (topic_id, kind, text, created_at) VALUES (?, 'prod', 'backfill', 'x')").run(s.topic);
  await s.engine.mergedCard({ topic_id: s.topic, url: "a", number: 12 });
  assert.deepEqual(s.cards()[0].actions.map((a) => a.op), ["notion_status"]);
  const t = setup({ status: "Code review" });
  t.db.prepare("INSERT INTO meta (k, v) VALUES ('setting.prod.url', '')").run();
  t.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'merged')").run(t.topic);
  await t.engine.mergedCard({ topic_id: t.topic, url: "a", number: 12 });
  assert.deepEqual(t.cards()[0].actions.map((a) => a.op), ["notion_status"]);
});

test("applying a notion_status card writes through the client, says it in the agent; refused once Notion went past it", async () => {
  const { db, topic, notion, engine } = setup({ status: "Ongoing" });
  const agent = engine.currentAssistant();
  assert.deepEqual(await engine.setNotionStatus(topic, "Code review", { agentId: agent, role: "review" }), { status: "Code review", changed: true, from: "Ongoing" });
  assert.deepEqual(notion.writes.at(-1).body, { properties: { Status: { status: { name: "Code review" } } } });
  assert.equal(db.prepare("SELECT notion_status FROM topics").get().notion_status, "Code review");
  assert.equal(engine.events(agent).find((e) => e.type === "notion").data.status, "Code review");
  await assert.rejects(engine.setNotionStatus(topic, "Ongoing", { agentId: agent, role: "doing" }), /déjà en « Code review »/);
  await assert.rejects(engine.setNotionStatus(topic, "Shipped", { role: "next_deploy" }), /n'est pas un statut de Bugs/);
  assert.equal(notion.writes.length, 1);
  assert.match(engine.events(agent).filter((e) => e.type === "error").at(-1).data.message, /déjà en « Code review »/);
});

test("the settings' list: each database with its options, guess, override and roles; an override is checked", async () => {
  const { statuses } = setup();
  const [bugs] = await statuses.databases();
  assert.equal(bugs.title, "Bugs");
  assert.deepEqual(bugs.options.map((o) => o.name), FAKE_DATABASES[0].options.map((o) => o.name));
  assert.deepEqual(bugs.roles, { doing: "Ongoing", review: "Code review", next_deploy: "Fixed next deploy" });
  const set = await statuses.setRoles("fakebugs", { review: "", next_deploy: "Success" });
  assert.deepEqual(set.override, { review: "", next_deploy: "Success" });
  assert.deepEqual(set.roles, { doing: "Ongoing", review: null, next_deploy: "Success" });
  assert.deepEqual((await statuses.setRoles("fakebugs", { next_deploy: null })).roles.next_deploy, "Fixed next deploy", "null: back to the guess");
  await assert.rejects(statuses.setRoles("fakebugs", { doing: "Nope" }), /n'est pas un statut de Bugs/);
});

test("a database's schema is read once a day, the stale one kept while Notion is down", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "status-")), "inbox.db"));
  let t = 0, reads = 0, down = false;
  const fake = createFakeNotion({ log: () => {} });
  const notion = async (path, ...rest) => { reads++; if (down) throw new Error("offline"); return fake(path, ...rest); };
  const s = createStatuses({ db, notion, now: () => t });
  await s.schema("fakebugs");
  await s.schema("fakebugs");
  assert.equal(reads, 1);
  t += 25 * 3600_000;
  down = true;
  assert.equal((await s.schema("fakebugs")).title, "Bugs");
  assert.equal(reads, 2);
});
