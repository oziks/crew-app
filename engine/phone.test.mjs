import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { createServer } from "node:http";
import { createPhones, feed, localPeer, notice, phoneHandler, setupHandler } from "./phone.mjs";
import { phoneLanguage } from "./phone/lang.js";

const fakeEngine = (db) => {
  db.exec("CREATE TABLE agent_events (agent_id INTEGER, seq INTEGER, type TEXT, data TEXT, at TEXT)");
  db.prepare("INSERT INTO agent_events VALUES (7, 1, 'text', ?, '2026-12-21T10:00:00Z')").run(JSON.stringify({ text: "Je pousse la branche." }));
  db.prepare("INSERT INTO agent_events VALUES (7, 2, 'permission', ?, '2026-12-21T10:01:00Z')")
    .run(JSON.stringify({ request_id: "r1", tool: "Bash", input: { command: "git push" }, reason: "sort de ta machine" }));
  const answers = [];
  return { db, answers,
    list: () => [
      { id: 7, kind: "fix", status: "input", topic_id: 165, title: "Export", label: null, pending: ["r1"], proposals: [], activity: null, suite: null },
      { id: 8, kind: "fix", status: "working", topic_id: 99, title: "Backfill", label: null, pending: [], proposals: [{ id: "c1", reason: "Clore ?", actions: [{ op: "done" }], at: "x" }], activity: { state: "thinking" }, suite: null },
      { id: 9, kind: "fix", status: "ended", topic_id: 1, title: "Old", pending: [], proposals: [] },
    ],
    answer: (id, r, a) => answers.push({ id, r, ...a }) };
};

test("pairing: a code from Crew, used once, traded for a token; wrong codes limited to five a minute", () => {
  const db = new DatabaseSync(":memory:");
  let t = 0;
  const phones = createPhones(db, { now: () => t });
  const { code } = phones.code();
  assert.match(code, /^[A-HJ-NP-Z2-9]{6}$/);
  assert.throws(() => phones.pair("AAAAAA"), /invalide/);
  const { token } = phones.pair(code.toLowerCase(), "iPhone");
  assert.equal(phones.check(token).name, "iPhone");
  assert.throws(() => phones.pair(code), /invalide/, "used once");
  assert.equal(phones.check("nope"), null);
  for (let i = 0; i < 3; i++) assert.throws(() => phones.pair("BBBBBB"), /invalide/);
  assert.throws(() => phones.pair("BBBBBB"), /Trop d'essais/, "the fifth failure in a minute locks pairing");
  t = 61_000;
  const fresh = phones.code();
  t += 5 * 60_000 + 1;
  assert.throws(() => phones.pair(fresh.code), /expiré/, "a code lasts five minutes");
  assert.equal(phones.list()[0].name, "iPhone");
  assert.ok(!JSON.stringify(phones.list()).includes(token), "only a hash of the token is kept");
  phones.remove(phones.list()[0].id);
  assert.equal(phones.check(token), null, "a removed phone is refused");
});

test("the feed: each open request with what it does and the agent's last words, the cards, the fleet at work", () => {
  const f = feed(fakeEngine(new DatabaseSync(":memory:")));
  assert.equal(f.requests.length, 1);
  assert.equal(f.requests[0].input.command, "git push");
  assert.deepEqual(f.requests[0].context, ["Je pousse la branche."]);
  assert.equal(f.cards[0].id, "c1");
  assert.deepEqual(f.fleet.map((a) => a.agent_id), [7, 8], "working or waiting, never ended");
});

test("the app's API: nothing without a phone's token; an answer reaches the agent, never as a standing rule", async () => {
  const db = new DatabaseSync(":memory:");
  const engine = fakeEngine(db);
  const phones = createPhones(db);
  const server = createServer(phoneHandler(engine, phones)).listen(0);
  const base = `http://127.0.0.1:${server.address().port}`;
  try {
    assert.equal((await fetch(`${base}/api/feed`)).status, 401);
    assert.equal((await fetch(`${base}/api/agents/7/answers/r1`, { method: "POST", body: "{}" })).status, 401);
    assert.equal((await fetch(`${base}/../server.mjs`)).status, 404);
    const { code } = phones.code();
    const { token } = await (await fetch(`${base}/api/pair`, { method: "POST", body: JSON.stringify({ code }) })).json();
    const auth = { authorization: `Bearer ${token}` };
    assert.equal((await (await fetch(`${base}/api/feed`, { headers: auth })).json()).requests[0].request_id, "r1");
    const r = await fetch(`${base}/api/agents/7/answers/r1`, { method: "POST", headers: auth, body: JSON.stringify({ allow: true, remember: true }) });
    assert.equal(r.status, 202);
    assert.deepEqual(engine.answers, [{ id: 7, r: "r1", allow: true, message: null, input: undefined }]);
  } finally { server.close(); }
});

test("notifications: a phone subscribes with a valid subscription only; a request reads as who asks and what", async () => {
  const db = new DatabaseSync(":memory:");
  const engine = fakeEngine(db);
  db.exec("CREATE TABLE agents (id INTEGER, kind TEXT, topic_id INTEGER); CREATE TABLE topics (id INTEGER, title TEXT)");
  db.exec("INSERT INTO agents VALUES (7, 'fix', 165); INSERT INTO topics VALUES (165, 'Export perd les colonnes')");
  const phones = createPhones(db);
  const server = createServer(phoneHandler(engine, phones, { publicKey: "PUB" })).listen(0);
  const base = `http://127.0.0.1:${server.address().port}`;
  try {
    const { code } = phones.code();
    const { token } = await (await fetch(`${base}/api/pair`, { method: "POST", body: JSON.stringify({ code }) })).json();
    const auth = { authorization: `Bearer ${token}` };
    assert.deepEqual(await (await fetch(`${base}/api/push`, { headers: auth })).json(), { key: "PUB", on: false });
    const bad = await fetch(`${base}/api/push`, { method: "PUT", headers: auth, body: JSON.stringify({ subscription: { endpoint: "http://evil", keys: {} } }) });
    assert.equal(bad.status, 400, "only an https endpoint with its keys");
    const sub = { endpoint: "https://web.push.apple.com/x", keys: { p256dh: "k", auth: "a" }, extra: 1 };
    assert.equal((await fetch(`${base}/api/push`, { method: "PUT", headers: auth, body: JSON.stringify({ subscription: sub }) })).status, 200);
    assert.deepEqual(phones.subscriptions()[0].sub, { endpoint: sub.endpoint, keys: sub.keys });
    assert.equal(phones.list()[0].notifies, true);
  } finally { server.close(); }
  const n = notice(engine, { agent_id: 7, type: "permission", data: { request_id: "r1", tool: "Bash", input: { command: "git push" } } });
  assert.deepEqual([n.title, n.body, n.tag, n.badge], ["#165 Export perd les colonnes", "Autorisation : git push", "7:r1", 1]);
  assert.equal(notice(engine, { agent_id: 7, data: { request_id: "q", tool: "AskUserQuestion", input: { questions: [{ question: "Où ?" }] } } }).body, "Question : Où ?");
});

test("the phone app's language: the phone's when French or English, else Crew's, which the pages carry", async () => {
  assert.equal(phoneLanguage(["fr-FR", "en-US"], "en"), "fr");
  assert.equal(phoneLanguage(["en-US", "fr-FR"], "fr"), "en");
  assert.equal(phoneLanguage(["de-DE", "en-US"], "fr"), "fr", "a phone in neither: Crew's app language");
  assert.equal(phoneLanguage(["de-DE"], "en"), "en");
  assert.equal(phoneLanguage([], "xx"), "en");
  const db = new DatabaseSync(":memory:");
  const app = createServer(phoneHandler(fakeEngine(db), createPhones(db), { language: () => "fr" })).listen(0);
  const setup = createServer(setupHandler({ caFile: "/dev/null", appUrl: "https://mac.local/", language: () => "en" })).listen(0);
  try {
    assert.match(await (await fetch(`http://127.0.0.1:${app.address().port}/`)).text(), /data-crew-language="fr"/);
    const page = await (await fetch(`http://127.0.0.1:${setup.address().port}/`)).text();
    assert.match(page, /data-crew-language="en"/);
    assert.ok(page.includes('href="https://mac.local/"') && !page.includes("{{"));
    assert.match(await (await fetch(`http://127.0.0.1:${setup.address().port}/lang.js`)).text(), /export const phoneLanguage/);
  } finally { app.close(); setup.close(); }
});

test("only this network reaches the phone's servers: never a global IPv6 address from elsewhere", () => {
  const own = ["2001:0861:4240:0b80"];
  for (const a of ["192.168.1.20", "::ffff:192.168.1.20", "10.0.0.4", "172.20.1.1", "127.0.0.1", "::1", "fe80::1c2:3ff:fe4:5", "fd12:3456::1", "2001:861:4240:b80:1234::9"]) {
    assert.ok(localPeer(a, own), a);
  }
  for (const a of ["8.8.8.8", "::ffff:81.2.3.4", "2001:861:9999:1::1", "2a01:e0a::1", "172.32.0.1", undefined]) {
    assert.ok(!localPeer(a, own), String(a));
  }
});
