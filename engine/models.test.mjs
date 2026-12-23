import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { openDb } from "../notion.mjs";
import { Engine } from "./engine.mjs";
import { DEFAULTS, USES, choiceFor, listModels, setModel } from "./models.mjs";
import { createApi, summaryOptions } from "./server.mjs";

const fresh = () => openDb(join(mkdtempSync(join(tmpdir(), "models-")), "inbox.db"));
const until = async (ok) => { for (let i = 0; i < 100 && !ok(); i++) await new Promise((r) => setTimeout(r, 10)); };

// A fake SDK recording each session's options; its query answers setModel and applyFlagSettings, as the real one does.
const recording = (calls, live = []) => ({ prompt, options }) => {
  calls.push(options);
  const gen = (async function* () {
    yield { type: "system", subtype: "init", model: options.model, session_id: options.sessionId ?? options.resume };
    for await (const _ of prompt) {
      if (options.abortController.signal.aborted) return;
      yield { type: "assistant", message: { content: [{ type: "text", text: "ok" }] } };
      yield { type: "result", subtype: "success", total_cost_usd: 0, num_turns: 1, duration_ms: 1 };
    }
  })();
  gen.setModel = async (m) => live.push(["model", m]);
  gen.applyFlagSettings = async (s) => live.push(["flags", s]);
  return gen;
};

test("the defaults: Opus 5.5 everywhere, low for the assistant, the ticket drafter, the summaries and the sub-agents, medium for the rest", () => {
  assert.deepEqual(USES, ["assistant", "fix", "analyse", "chat", "pilot", "tickets", "summary", "subagent", "subagent_medium"]);
  const db = fresh();
  const effort = Object.fromEntries(USES.map((u) => [u, choiceFor(db, u).effort]));
  assert.deepEqual(effort, { assistant: "low", fix: "medium", analyse: "medium", chat: "medium", pilot: "medium", tickets: "low", summary: "low",
    subagent: "low", subagent_medium: "medium" });
  assert.ok(USES.every((u) => choiceFor(db, u).model === "claude-opus-5-5"));
  assert.equal(choiceFor(db, "other"), null, "a use the table does not know inherits, as before");
});

test("an override applies; the default or empty puts the default back; an invalid one is refused", () => {
  const db = fresh();
  assert.deepEqual(setModel(db, "fix", { effort: "high", model: "claude-sonnet-5-5" }).override, { effort: "high", model: "claude-sonnet-5-5" });
  assert.deepEqual(choiceFor(db, "fix"), { model: "claude-sonnet-5-5", effort: "high" });
  setModel(db, "fix", { model: "" });
  setModel(db, "fix", { effort: "medium" }); // the default itself: no override kept
  assert.deepEqual(listModels(db).uses.find((u) => u.use === "fix").override, {});
  assert.throws(() => setModel(db, "fix", { effort: "turbo" }), /not one of/);
  assert.throws(() => setModel(db, "fix", { temperature: "1" }), /unknown field/);
  assert.throws(() => setModel(db, "nope", { effort: "low" }), /unknown use/);
});

test("a value that is no longer valid in the database falls back to the default", () => {
  const db = fresh();
  db.prepare("INSERT INTO meta (k, v) VALUES ('models.chat.effort', 'ultra'), ('models.chat.model', 'claude-opus-4-1')").run();
  assert.deepEqual(choiceFor(db, "chat"), DEFAULTS.chat);
  assert.deepEqual(listModels(db).uses.find((u) => u.use === "chat").override, {});
});

test("summaries run on Opus 5.5 at low effort by default, Alex's choice otherwise", () => {
  const db = fresh();
  assert.deepEqual(summaryOptions(db), { model: "claude-opus-5-5", effort: "low" });
  setModel(db, "summary", { model: "claude-haiku-5-5" });
  assert.deepEqual(summaryOptions(db), { model: "claude-haiku-5-5", effort: "low" });
});

test("each agent kind starts with its model and effort", async () => {
  const db = fresh();
  const topic = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p', 'Bug', 'u', 'assigned', '', 'triaged', 'x', 'x') RETURNING id`).get().id;
  const calls = [];
  const engine = new Engine({ db, query: recording(calls), worktree: async (id) => `/wt/${id}`, prompt: async () => "go" });
  setModel(db, "analyse", { effort: "xhigh" });
  const fix = await engine.start({ topicId: topic, kind: "fix" });
  const analyse = await engine.start({ topicId: topic, kind: "analyse" });
  const chat = await engine.start({ topicId: topic, kind: "chat" });
  engine.send(chat, "regarde");
  await engine.draftTickets("deux sujets");
  const pilot = await engine.startPilot({ topicIds: [topic], text: "go" });
  const assistant = engine.assistant();
  engine.send(assistant, "salut");
  const seen = calls.map((o) => [o.model, o.effort]);
  assert.deepEqual(seen, [
    ["claude-opus-5-5", "medium"], ["claude-opus-5-5", "xhigh"], ["claude-opus-5-5", "medium"],
    ["claude-opus-5-5", "low"], ["claude-opus-5-5", "medium"], ["claude-opus-5-5", "low"]]);
  for (const id of [fix, analyse, chat, pilot, assistant]) engine.stop(id);
});

test("a running conversation takes a changed model or effort on its next turn", async () => {
  const db = fresh();
  const calls = [];
  const live = [];
  const engine = new Engine({ db, query: recording(calls, live), worktree: async () => "/wt", prompt: async () => "go" });
  const id = engine.assistant();
  engine.send(id, "un");
  await until(() => engine.events(id).some((e) => e.type === "result"));
  engine.send(id, "deux");
  assert.deepEqual(live, [], "nothing changed: nothing sent");
  setModel(db, "assistant", { effort: "high", model: "claude-sonnet-5-5" });
  engine.send(id, "trois");
  engine.send(id, "quatre");
  assert.deepEqual(live, [["model", "claude-sonnet-5-5"], ["flags", { effortLevel: "high" }]], "once, on the next turn");
  assert.equal(calls.length, 1, "the same session");
  engine.stop(id);
});

test("the settings' routes: listed, set, the default back, an invalid value a 400", async () => {
  const db = fresh();
  const api = createApi({ db }, { token: "t" });
  await new Promise((r) => api.server.listen(0, "127.0.0.1", r));
  const base = `http://127.0.0.1:${api.server.address().port}`;
  const call = (method, path, body) => fetch(base + path, { method, headers: { authorization: "Bearer t", "content-type": "application/json" }, body: body && JSON.stringify(body) });
  try {
    const list = await (await call("GET", "/models")).json();
    assert.deepEqual(list.efforts, ["low", "medium", "high", "xhigh", "max"]);
    assert.deepEqual(list.models, ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]);
    assert.deepEqual(list.uses[0], { use: "assistant", default: DEFAULTS.assistant, override: {}, choice: DEFAULTS.assistant });
    const set = await (await call("PUT", "/models/tickets", { effort: "max" })).json();
    assert.deepEqual(set.use.choice, { model: "claude-opus-5-5", effort: "max" });
    assert.deepEqual((await (await call("PUT", "/models/tickets", { effort: "" })).json()).use.override, {});
    assert.equal((await call("PUT", "/models/tickets", { effort: "fast" })).status, 400);
    assert.equal((await call("PUT", "/models/nope", { effort: "low" })).status, 404);
  } finally { api.server.closeAllConnections?.(); api.server.close(); }
});
