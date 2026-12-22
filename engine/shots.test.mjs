import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { openDb } from "../notion.mjs";
import { Engine } from "./engine.mjs";
import { pathOf, stepOf, topicShots } from "./shots.mjs";
import { USER_KEY } from "./assistants.mjs";

// A ticket with agents whose events are written as the engine writes them.
const setup = () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "shots-")), "inbox.db"));
  const topic = (title) => db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES (?, ?, 'https://notion.so/p', 'assigned', '', 'triaged', 'x', 'x') RETURNING id`).get(title, title).id;
  const agent = (topicId, kind) => db.prepare(`INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at, status_at)
    VALUES (?, ?, 's', 'engine', '/wt', 'input', 'x', 'x') RETURNING id`).get(topicId, kind).id;
  let clock = 0;
  const emit = (id, type, data) => db.prepare(`INSERT INTO agent_events (agent_id, seq, type, data, at)
    VALUES (?, (SELECT ifnull(max(seq), 0) + 1 FROM agent_events WHERE agent_id = ?), ?, ?, ?) RETURNING seq`)
    .get(id, id, type, JSON.stringify(data), `2026-12-18T10:00:${String(clock++).padStart(2, "0")}.000Z`).seq;
  const call = (id, tid, name, input) => emit(id, "tool", { id: tid, name: `mcp__browser__browser_${name}`, input });
  const result = (id, tid, extra = {}) => emit(id, "tool_result", { tool_use_id: tid, is_error: false, preview: "", ...extra });
  return { db, topic, agent, emit, call, result };
};

test("a ticket's screenshots across its agents, newest first, each captioned with its page and the step before it", () => {
  const { db, topic, agent, emit, call, result } = setup();
  const t = topic("Bouton effacer");
  const other = topic("Autre ticket");
  const a = agent(t, "chat");
  const b = agent(t, "fix");
  const elsewhere = agent(other, "chat");
  const asked = emit(a, "user", { text: "Vérifie le bouton effacer" });
  call(a, "n1", "navigate", { url: "http://localhost:3000/campaigns?tab=leads" });
  result(a, "n1", { preview: "### Page\n- Page URL: http://localhost:3000/campaigns?tab=leads\n- Page Title: Campagnes" });
  call(a, "s1", "take_screenshot", {});
  const s1 = result(a, "s1", { images: ["/out/a/page-1.png"] });
  call(a, "c1", "click", { element: "Bouton Effacer la recherche", ref: "e12" });
  result(a, "c1", { preview: "- Page URL: http://localhost:3000/campaigns?tab=leads&q=" });
  call(a, "s2", "take_screenshot", { fullPage: true });
  const s2 = result(a, "s2", { images: ["/out/a/page-2.png", "/out/a/gone.png"] });
  emit(a, "tool", { id: "r1", name: "Read", input: { file_path: "/x" } }); // not a browser call: no step
  call(b, "n2", "navigate", { url: "http://localhost:3000/settings" });
  call(b, "s3", "take_screenshot", {});
  const s3 = result(b, "s3", { images: ["/out/b/page-1.png"] });
  call(elsewhere, "s4", "take_screenshot", {});
  result(elsewhere, "s4", { images: ["/out/c/page-1.png"] });

  const shots = topicShots(db, t, { exists: (p) => !p.includes("gone"), label: Engine.LABEL });
  assert.deepEqual(shots.map((s) => [s.agent_id, s.seq, s.path]), [
    [b, s3, "/out/b/page-1.png"], [a, s2, "/out/a/page-2.png"], [a, s1, "/out/a/page-1.png"],
  ], "newest first, the other ticket's and the missing file left out");
  assert.deepEqual(shots[1], { agent_id: a, kind: "chat", label: "Vérifie le bouton effacer", seq: s2, index: 0, at: shots[1].at,
    path: "/out/a/page-2.png", url: "http://localhost:3000/campaigns?tab=leads&q=", page: "/campaigns?tab=leads&q=",
    step: "Clic sur « Bouton Effacer la recherche »", verify: null, full_page: true, element: null,
    prompt: "Vérifie le bouton effacer", prompt_seq: asked });
  assert.equal(shots[2].step, "Ouvre la page");
  assert.equal(shots[2].page, "/campaigns?tab=leads");
  assert.equal(shots[0].url, "http://localhost:3000/settings", "a navigation's URL when its result said none");
  assert.equal(shots[0].kind, "fix");
  assert.deepEqual(topicShots(db, other, { exists: () => false }), [], "files gone: nothing to show");
  assert.deepEqual(topicShots(db, 9999), [], "no agents: none");
});

test("a screenshot taken while playing an applied verify card names the card", () => {
  const { db, topic, agent, emit, call, result } = setup();
  const t = topic("Vérif");
  const a = agent(t, "fix");
  emit(a, "proposal", { id: "v1", reason: "avant la PR", actions: [{ topic_id: t, op: "verify", title: "Bouton effacer", text: "Ouvrir /leads\nTaper « a »" }] });
  call(a, "s0", "take_screenshot", {});
  result(a, "s0", { images: ["/out/0.png"] });
  emit(a, "proposal_answer", { proposal_id: "v1", applied: true });
  call(a, "s1", "take_screenshot", {});
  result(a, "s1", { images: ["/out/1.png"] });
  const [after, before] = topicShots(db, t, { exists: () => true });
  assert.equal(before.verify, null, "before Alex applied it");
  assert.equal(after.verify, "Bouton effacer");
});

test("each screenshot names the prompt of its turn: the opening context, then Alex's, Crew's or a pilot's message", () => {
  const { db, topic, agent, emit, call, result } = setup();
  const t = topic("Prompts");
  const a = agent(t, "chat");
  const b = agent(t, "fix");
  const opening = emit(a, "context", { text: "Contexte : ticket Notion « Bouton effacer »\n\nTu travailles dans /wt." });
  call(a, "s0", "take_screenshot", {});
  result(a, "s0", { images: ["/out/a/0.png"] });
  const mine = emit(a, "user", { text: `Regarde la page des leads   et prends une capture ${"très ".repeat(30)}précise\nmerci`, from: USER_KEY });
  emit(a, "text", { text: "Je regarde." }); // the agent's own words start nothing
  call(a, "s1", "take_screenshot", {});
  result(a, "s1", { images: ["/out/a/1.png"] });
  const crew = emit(a, "user", { text: "Vas-y : joue ce scénario dans ton navigateur\n1. Ouvrir /leads", from: "crew" });
  emit(a, "context", { text: "a later context replaces no prompt" });
  call(a, "s2", "take_screenshot", {});
  result(a, "s2", { images: ["/out/a/2.png"] });
  const pilot = emit(b, "user", { text: "Corrige le bouton puis vérifie-le", from: "pilot" });
  call(b, "s3", "take_screenshot", {});
  result(b, "s3", { images: ["/out/b/3.png"] });
  const byPath = new Map(topicShots(db, t, { exists: () => true }).map((s) => [s.path, s]));
  const of = (p) => [byPath.get(p).prompt, byPath.get(p).prompt_seq];
  assert.deepEqual(of("/out/a/0.png"), ["Contexte : ticket Notion « Bouton effacer »…", opening], "the opening turn: its context, its first line");
  const [said, seq] = of("/out/a/1.png");
  assert.equal(seq, mine, "Alex's message");
  assert.equal(said.length, 90, "in one line, cut");
  assert.ok(said.startsWith("Regarde la page des leads et prends une capture très") && said.endsWith("…"), said);
  assert.deepEqual(of("/out/a/2.png"), ["Vas-y : joue ce scénario dans ton navigateur…", crew], "Crew's message, not a later context");
  assert.deepEqual(of("/out/b/3.png"), ["Corrige le bouton puis vérifie-le", pilot], "each agent its own: a pilot's brief");
});

test("steps and paths read as captions", () => {
  assert.equal(stepOf("mcp__browser__browser_type", { element: "Champ recherche", text: "acme" }), "Saisit « acme » dans Champ recherche");
  assert.equal(stepOf("mcp__browser__browser_press_key", { key: "Enter" }), "Appuie sur Enter");
  assert.equal(stepOf("mcp__browser__browser_snapshot", {}), null);
  assert.equal(stepOf("mcp__browser__browser_click", { element: "x".repeat(80) }).length, "Clic sur « ".length + 60 + " »".length);
  assert.equal(pathOf("http://localhost:3000/a/b?c=1#d"), "/a/b?c=1#d");
  assert.equal(pathOf("not a url"), null);
});
