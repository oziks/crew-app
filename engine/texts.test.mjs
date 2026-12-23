import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { detect, snapshot } from "../detect.mjs";
import { openDb } from "../notion.mjs";
import { held } from "./cleanup.mjs";
import { accessError } from "./notion-status.mjs";
import { decide } from "./policy.mjs";
import { createReminders } from "./reminders.mjs";
import { stepOf } from "./shots.mjs";
import { noNotion, ui } from "./texts.mjs";

// The tests run French (setup-tests.mjs); these say the same things in English.
const inEnglish = async (fn) => {
  const before = process.env.CREW_LANGUAGE;
  process.env.CREW_LANGUAGE = "en";
  try { return await fn(); } finally { process.env.CREW_LANGUAGE = before; }
};

test("ui: the French text in French, the English one in English, picked at each call", async () => {
  assert.equal(ui("Rappel", "Reminder"), "Rappel");
  assert.equal(noNotion(), "Notion n'est pas branché sur ce moteur");
  await inEnglish(() => {
    assert.equal(ui("Rappel", "Reminder"), "Reminder");
    assert.equal(noNotion(), "Notion is not connected to this engine");
  });
});

test("a held call's reason, a browser step and a Notion refusal in English", async () => {
  const cwd = "/Users/m/Projects/worktree/ticket-147";
  assert.equal(decide("Write", { file_path: "/etc/x" }, { cwd }).reason, "écrit hors du worktree");
  await inEnglish(() => {
    assert.equal(decide("Write", { file_path: "/etc/x" }, { cwd }).reason, "writes outside the worktree");
    assert.equal(decide("Bash", { command: "git push" }, { cwd }).reason, "leaves your machine or cannot be undone");
    assert.equal(stepOf("mcp__browser__browser_click", { element: "Clear" }), "Clicks “Clear”");
    assert.equal(stepOf("mcp__browser__browser_type", { element: "Search", text: "acme" }), "Types “acme” in Search");
    assert.match(accessError("Notion: 403 restricted_resource"), /^the inbox's Notion integration cannot edit this page/);
  });
});

test("the journal lines detect writes, in English", async () => {
  const ME = "me-id";
  const page = (props) => ({ id: "p1", created_time: "2026-12-11T10:00:00Z", created_by: { id: "x" }, parent: { database_id: "db-1" },
    properties: { Name: { type: "title", title: [{ plain_text: "W1" }] }, ...props } });
  const people = (...ids) => ({ type: "people", people: ids.map((id) => ({ id })) });
  const status = (name) => ({ type: "status", status: { name } });
  const prev = snapshot(page({ Dev: people(ME), Lifecycle: status("Backlog") }));
  const comment = { created_by: { id: "lea" }, rich_text: [{ plain_text: "Léa : still broken" }] };
  const fr = detect({ page: page({ Dev: people(ME), Lifecycle: status("Ongoing") }), prev, userId: ME, comments: [comment] });
  assert.deepEqual(fr.events.map((e) => e.detail), ["Statut de ton ticket, Lifecycle : Backlog → Ongoing", "Commentaire sur ton ticket : Léa : still broken"]);
  await inEnglish(() => {
    const en = detect({ page: page({ Dev: people(ME), Lifecycle: status("Ongoing") }), prev, userId: ME, comments: [comment] });
    assert.deepEqual(en.events.map((e) => e.detail), ["Status of your ticket, Lifecycle: Backlog → Ongoing", "Comment on your ticket: Léa : still broken"]);
    assert.deepEqual(en.events.map((e) => e.kind), ["status", "comment"], "the kinds the app reads never change");
    const fresh = detect({ page: page({ Dev: people(ME) }), prev: undefined, userId: ME });
    assert.equal(fresh.events[0].detail, "Assigned to you");
  });
});

test("a due reminder in English: its journal line and its notification", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "texts-")), "inbox.db"));
  const topic = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at, seen_at)
    VALUES ('p', 'Drift', 'u', 'assigned', '', 'triaged', 'x', 'x', 'x') RETURNING id`).get().id;
  const told = [];
  const r = createReminders({ db, clock: () => new Date("2026-12-18T10:00:00.000Z"), notify: async (title, text) => told.push(`${title} | ${text}`) });
  r.set(topic, { kind: "wait", due_at: "2026-12-18T09:30:00.000Z", text: "Sam on the examples" });
  await inEnglish(() => r.tick());
  assert.match(db.prepare("SELECT log FROM topics WHERE id = ?").get(topic).log, /reminder: Follow up: Sam on the examples$/);
  assert.deepEqual(told, [`#${topic} · Follow up | Sam on the examples`]);
});

test("why a worktree stays, in English", async () => {
  const dir = mkdtempSync(join(tmpdir(), "held-"));
  const { execFileSync } = await import("node:child_process");
  execFileSync("git", ["init", "-q", dir]);
  execFileSync("sh", ["-c", `echo x > ${dir}/a`]);
  assert.equal(await held(dir), "fichiers modifiés");
  assert.equal(await inEnglish(() => held(dir)), "modified files");
});
