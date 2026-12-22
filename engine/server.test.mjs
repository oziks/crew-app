import assert from "node:assert/strict";
import { test } from "node:test";
import { createApi, createTickets } from "./server.mjs";
import { openDb } from "../notion.mjs";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { USER_KEY } from "./assistants.mjs";

// The API against a recording fake engine, on a random port.
const setup = async () => {
  const calls = [];
  const engine = {
    list: () => [{ id: 1, status: "input", pending: ["r1"] }],
    start: async (args) => { calls.push(["start", args]); return 7; },
    events: (id, after) => { calls.push(["events", id, after]); return []; },
    send: (id, text, opts) => calls.push(["send", id, text, opts]),
    answer: (id, rid, body) => calls.push(["answer", id, rid, body]),
    stop: (id) => calls.push(["stop", id]),
    draftTickets: async (summary) => { calls.push(["draft", summary]); return 9; },
    assistants: () => [{ id: 11, title: "Release" }],
    renameAssistant: (id, title) => { calls.push(["rename", id, title]); return { title }; },
    archiveAssistant: (id) => { calls.push(["archive", id]); return { status: "ended" }; },
    reopenAssistant: (id) => { calls.push(["reopen", id]); return { status: "input" }; },
    assistant: (brief, opts) => { calls.push(opts ? ["assistant", brief, opts] : ["assistant", brief]); return opts?.fresh ? 12 : 11; },
    answerProposal: (id, p, applied, opts) => calls.push(["proposal", id, p, applied, opts]),
    shots: (topic) => { calls.push(["shots", topic]); return [{ agent_id: 7, seq: 4, path: "/out/page-1.png" }]; },
    setNotionStatus: async (topic, status, opts) => { calls.push(["notionStatus", topic, status, opts]); return { status, changed: true }; },
    statuses: {
      databases: async () => [{ id: "db1", title: "Bugs" }],
      setRoles: async (dbId, roles) => { calls.push(["roles", dbId, roles]); return { id: dbId }; },
    },
    sites: {
      list: () => [{ host: "app.example.com", session_at: "2026-12-18T10:00:00Z", autonomous: true, autonomous_at: "2026-12-18T10:00:00Z" }],
      forgetSession: (h) => calls.push(["forgetSession", h]),
      revoke: (h) => calls.push(["revoke", h]),
    },
  };
  const tickets = {
    bases: async () => [{ id: "db1", title: "Stories" }],
    create: async (args) => { calls.push(["create", args]); return { topic_id: 42, title: args.title, existed: false }; },
  };
  const api = createApi(engine, { token: "secret", tickets });
  await new Promise((r) => api.server.listen(0, "127.0.0.1", r));
  const base = `http://127.0.0.1:${api.server.address().port}`;
  const call = (method, path, body, token = "secret") => fetch(base + path, {
    method, headers: { authorization: `Bearer ${token}`, "content-type": "application/json" }, body: body && JSON.stringify(body),
  });
  return { api, calls, call, base, close: () => api.server.close() };
};

// Closes the server even when an assertion fails: an open one keeps the test run from ever ending.
const withApi = (body) => async () => {
  const ctx = await setup();
  try { await body(ctx); } finally { ctx.api.server.closeAllConnections?.(); ctx.close(); }
};

test("every route needs the token", withApi(async ({ call }) => {
  assert.equal((await call("GET", "/agents", undefined, "wrong")).status, 401);
  assert.equal((await call("GET", "/agents", undefined, "")).status, 401);
  assert.equal((await call("GET", "/health")).status, 200);
}));

test("routes reach the engine with their arguments", withApi(async ({ call, calls }) => {
  assert.deepEqual(await (await call("POST", "/agents", { topic_id: "12", kind: "fix" })).json(), { id: 7 });
  assert.equal((await call("GET", "/agents/7/events?after=3")).status, 200);
  assert.equal((await call("POST", "/agents/7/messages", { text: "go" })).status, 202);
  assert.equal((await call("POST", "/agents/7/answers/r1", { allow: true })).status, 202);
  assert.equal((await call("POST", "/agents/7/stop")).status, 202);
  assert.equal((await call("GET", "/nope")).status, 404);
  assert.deepEqual(calls, [
    ["start", { topicId: 12, kind: "fix", text: undefined, brief: undefined, message: undefined, background: true }], ["events", 7, 3], ["send", 7, "go", { from: USER_KEY }], ["answer", 7, "r1", { allow: true }], ["stop", 7],
  ]);
}));

test("engine errors keep their status", withApi(async ({ api, call }) => {
  api.server.removeAllListeners("request");
  const failing = createApi({ list: () => { throw Object.assign(new Error("no engine agent 9"), { status: 404 }); } }, { token: "secret" });
  api.server.on("request", failing.server.listeners("request")[0]);
  const res = await call("GET", "/agents");
  assert.equal(res.status, 404);
  assert.deepEqual(await res.json(), { error: "no engine agent 9" });
}));

test("/events streams what the engine broadcasts", withApi(async ({ api, base }) => {
  const res = await fetch(`${base}/events`, { headers: { authorization: "Bearer secret" } });
  const reader = res.body.getReader();
  await reader.read(); // ": connected"
  api.broadcast({ agent_id: 7, seq: 1, type: "text", data: { text: "salut" } });
  const { value } = await reader.read();
  assert.match(new TextDecoder().decode(value), /"type":"text".*"salut"/);
  await reader.cancel();
}));

test("a ticket's summary comes from the summaries", async () => {
  const api = createApi({}, { token: "secret", summaries: { get: (id) => ({ topic_id: id, summary: "S", pending: false }) } });
  await new Promise((r) => api.server.listen(0, "127.0.0.1", r));
  try {
    const res = await fetch(`http://127.0.0.1:${api.server.address().port}/topics/4/summary`, { headers: { authorization: "Bearer secret" } });
    assert.deepEqual(await res.json(), { topic_id: 4, summary: "S", pending: false });
  } finally { api.server.closeAllConnections?.(); api.server.close(); }
});

test("a title makes a ticket now, a longer text goes to the drafting agent", withApi(async ({ call, calls }) => {
  assert.deepEqual(await (await call("GET", "/bases")).json(), { bases: [{ id: "db1", title: "Stories" }] });
  assert.deepEqual(await (await call("POST", "/tickets", { base: "db1", title: "Export CSV" })).json(), { topic_id: 42, title: "Export CSV", existed: false });
  assert.deepEqual(await (await call("POST", "/tickets", { summary: "Sacha : deux bugs…" })).json(), { id: 9 });
  assert.deepEqual(calls, [["create", { base: "db1", title: "Export CSV" }], ["draft", "Sacha : deux bugs…"]]);
}));

test("a ticket goes only to a watched base, assigned to Alex, and lands in the inbox", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "tickets-")), "inbox.db"));
  const sent = [];
  const notion = async (path, body) => {
    sent.push([path, body]);
    if (path === "databases/db1") return { title: [{ plain_text: "Stories" }], properties: { Name: { type: "title" }, Dev: { type: "people" } } };
    if (path === "pages") return { id: "p1", url: "https://notion.so/p1", properties: { Name: { type: "title", title: [{ plain_text: body.properties.Name.title[0].text.content }] } }, last_edited_time: "2026-12-17T10:00:00.000Z", created_time: "2026-12-17T10:00:00.000Z", parent: { database_id: "db1" } };
    if (path.startsWith("comments")) return { results: [], has_more: false };
    throw new Error(`unexpected ${path}`);
  };
  const t = await createTickets(db, { notion, ids: ["db1"], userId: "u1" });
  assert.deepEqual(await t.bases(), [{ id: "db1", title: "Stories" }]);
  await assert.rejects(t.create({ base: "other", title: "x" }), /Base inconnue/);
  await assert.rejects(t.create({ base: "db1", title: "  " }), /Titre vide/);
  const r = await t.create({ base: "db1", title: "Export CSV coupe les accents" });
  assert.equal(r.title, "Export CSV coupe les accents");
  assert.equal(db.prepare("SELECT title FROM topics WHERE id = ?").get(r.topic_id).title, "Export CSV coupe les accents");
  assert.deepEqual(sent.find(([p]) => p === "pages")[1].properties.Dev, { people: [{ id: "u1" }] });
});

test("the assistant's routes: today's conversation, and a card answered", withApi(async ({ call, calls }) => {
  assert.deepEqual(await (await call("POST", "/assistant", { brief: "T’attend : #3" })).json(), { id: 11 });
  assert.deepEqual(calls.at(-1), ["assistant", "T’attend : #3"]);
  assert.deepEqual(await (await call("POST", "/assistant", { brief: "T’attend : #3", fresh: true })).json(), { id: 12 }, "fresh: a new conversation");
  assert.deepEqual(calls.at(-1), ["assistant", "T’attend : #3", { fresh: true }]);
  assert.deepEqual(await (await call("GET", "/assistants")).json(), { assistants: [{ id: 11, title: "Release" }] });
  const made = await call("POST", "/assistants", { brief: "b" });
  assert.equal(made.status, 201);
  assert.deepEqual(await made.json(), { id: 12 });
  assert.deepEqual(calls.at(-1), ["assistant", "b", { fresh: true }]);
  assert.deepEqual(await (await call("PUT", "/assistants/11", { title: "Mon matin" })).json(), { title: "Mon matin" });
  assert.deepEqual(calls.at(-1), ["rename", 11, "Mon matin"]);
  assert.deepEqual(await (await call("POST", "/assistants/11/archive")).json(), { status: "ended" });
  assert.deepEqual(await (await call("POST", "/assistants/11/reopen")).json(), { status: "input" });
  assert.deepEqual(calls.slice(-2), [["archive", 11], ["reopen", 11]]);
  assert.equal((await call("POST", "/agents/11/proposals/ab12", { applied: true })).status, 200);
  assert.deepEqual(calls.at(-1), ["proposal", 11, "ab12", true, { then: undefined, always: undefined }]);
}));

test("the test browser's sites: listed, a session or an autonomy forgotten by host; an autonomy card's toujours", withApi(async ({ call, calls }) => {
  assert.equal((await (await call("GET", "/sites")).json()).sites[0].host, "app.example.com");
  assert.equal((await call("DELETE", "/sites/app.example.com/session")).status, 200);
  assert.equal((await call("DELETE", "/sites/app.example.com/autonomy")).status, 200);
  assert.equal((await call("POST", "/agents/7/proposals/c1", { applied: true, always: true })).status, 200);
  assert.equal((await call("DELETE", "/sites/app.example.com/session", undefined, "wrong")).status, 401);
  assert.deepEqual(calls, [["forgetSession", "app.example.com"], ["revoke", "app.example.com"], ["proposal", 7, "c1", true, { then: undefined, always: true }]]);
}));

test("a ticket's screenshots, for the app's gallery", withApi(async ({ call, calls }) => {
  assert.deepEqual(await (await call("GET", "/topics/147/shots")).json(), { shots: [{ agent_id: 7, seq: 4, path: "/out/page-1.png" }] });
  assert.deepEqual(calls, [["shots", 147]]);
}));

test("the Notion statuses: listed, a database's roles set, a card's status written", withApi(async ({ call, calls }) => {
  assert.deepEqual(await (await call("GET", "/statuses")).json(), { databases: [{ id: "db1", title: "Bugs" }] });
  assert.equal((await call("PUT", "/statuses/db1", { review: "" })).status, 200);
  assert.deepEqual(await (await call("POST", "/topics/147/status", { status: " Code review ", role: "review", agent_id: "7" })).json(), { status: "Code review", changed: true });
  assert.equal((await call("POST", "/topics/147/status", { status: "" })).status, 400);
  assert.deepEqual(calls.filter((c) => ["roles", "notionStatus"].includes(c[0])), [
    ["roles", "db1", { review: "" }], ["notionStatus", 147, "Code review", { role: "review", agentId: 7 }]]);
}));
