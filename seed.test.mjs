import assert from "node:assert/strict";
import { test } from "node:test";
import { detect } from "./detect.mjs";
import { freshComments, openDb, seedPage } from "./notion.mjs";

const ME = "me-id";
const ticket = (status) => ({
  id: "p1",
  created_time: "2026-07-01T10:00:00Z",
  created_by: { id: "someone" },
  parent: { database_id: "db-1" },
  properties: {
    Name: { type: "title", title: [{ plain_text: "Contact source filter" }] },
    Dev: { type: "people", people: [{ id: ME }] },
    Status: { type: "status", status: { name: status } },
  },
});
const oldMention = { id: "c1", created_by: { id: "x" }, rich_text: [{ type: "mention", plain_text: "@Alex", mention: { user: { id: ME } } }] };

// The poller's view of a page on its next edit, as server.mjs computes it.
const pollEvents = (db, page, comments) => {
  const row = db.prepare("SELECT snapshot FROM pages WHERE id = ?").get(page.id);
  const prev = row ? JSON.parse(row.snapshot) : undefined;
  return detect({ page, prev, comments: freshComments(db, comments), userId: ME, since: "2026-12-12T10:00:00Z" }).events;
};

test("a backfilled ticket edited later raises only the change, not 'assigned' and its old comments again", () => {
  const db = openDb(":memory:");
  seedPage(db, ticket("In progress"), [oldMention]);
  assert.deepEqual(pollEvents(db, ticket("Solved"), [oldMention]).map((e) => e.kind), ["status"]);
});

test("without seeding, the same edit replays 'assigned' and the old mention", () => {
  const db = openDb(":memory:");
  assert.deepEqual(pollEvents(db, ticket("Solved"), [oldMention]).map((e) => e.kind), ["assigned", "mention"]);
});

test("seeding never overwrites a snapshot the poller already took", () => {
  const db = openDb(":memory:");
  seedPage(db, ticket("Solved"), []);
  seedPage(db, ticket("In progress"), []);
  assert.match(db.prepare("SELECT snapshot FROM pages WHERE id = 'p1'").get().snapshot, /Solved/);
});
