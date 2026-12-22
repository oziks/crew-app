import assert from "node:assert/strict";
import { test } from "node:test";
import { openDb } from "./notion.mjs";
import { createPoller } from "./poll.mjs";

const ME = "me-id";
const ticket = (id, { status = "In progress", editor = "pm", creator = "pm" } = {}) => ({
  id,
  url: `https://notion.so/${id}`,
  created_time: "2026-12-13T09:00:00Z",
  last_edited_time: "2026-12-13T10:00:00Z",
  created_by: { id: creator },
  last_edited_by: { id: editor },
  parent: { database_id: "db1" },
  properties: {
    Name: { type: "title", title: [{ plain_text: `Ticket ${id}` }] },
    Dev: { type: "people", people: [{ id: ME }] },
    Squad: { type: "select", select: { name: "Sales" } },
    Status: { type: "status", status: { name: status } },
  },
});
const fakeNotion = (state) => async (path) => (path === "search" ? { results: state.pages, has_more: false } : { results: [] });
const setup = () => {
  const db = openDb(":memory:");
  const state = { pages: [] };
  const notified = [];
  let t = Date.parse("2026-12-13T10:00:00Z");
  const poll = createPoller({ db, notion: fakeNotion(state), userId: ME, squad: "Sales", notify: (n) => notified.push(n), now: () => new Date((t += 60_000)).toISOString() });
  return { db, state, notified, poll };
};

test("first poll seeds silently, the next one stores and notifies a status change by someone else", async () => {
  const { db, state, notified, poll } = setup();
  state.pages = [ticket("a")];
  await poll();
  assert.equal(db.prepare("SELECT count(*) c FROM topics").get().c, 0);

  state.pages = [ticket("a", { status: "Solved" })];
  await poll();
  assert.deepEqual(notified.map((n) => n.events.map((e) => e.kind)), [["status"]]);
  assert.equal(db.prepare("SELECT state FROM topics").get().state, "triaged");
});

test("Alex's own status change neither notifies nor opens a topic", async () => {
  const { db, state, notified, poll } = setup();
  state.pages = [ticket("a")];
  await poll();
  state.pages = [ticket("a", { status: "Solved", editor: ME })];
  await poll();
  assert.equal(notified.length, 0);
  assert.equal(db.prepare("SELECT count(*) c FROM topics").get().c, 0);
});

test("a new ticket from an author Alex muted goes to ignored without a notification, others still notify", async () => {
  const { db, state, notified, poll } = setup();
  await poll(); // seed
  db.prepare("INSERT INTO muted_authors (id, example, muted_at) VALUES ('audit', 'tech#W1', '')").run();
  const newTicket = (id, creator) => {
    const p = { ...ticket(id, { creator, editor: creator }), created_time: "2026-12-13T11:00:00Z" };
    p.properties.Dev = { type: "people", people: [] };
    return p;
  };
  state.pages = [newTicket("b", "audit"), newTicket("c", "pm")];
  await poll();
  assert.deepEqual(notified.map((n) => n.title), ["Ticket c"]);
  assert.equal(db.prepare("SELECT state FROM topics WHERE page_id = 'b'").get().state, "ignored");
});

test("the topic carries the ticket's current Notion status and whether it is closed", async () => {
  const { db, state, poll } = setup();
  state.pages = [ticket("a")];
  await poll();
  state.pages = [ticket("a", { status: "In review" })];
  await poll();
  assert.deepEqual({ ...db.prepare("SELECT notion_status, notion_closed FROM topics").get() }, { notion_status: "In review", notion_closed: 0 });
  state.pages = [ticket("a", { status: "✅ Released", editor: ME })]; // the user's own edit: no event, status still synced
  await poll();
  assert.deepEqual({ ...db.prepare("SELECT notion_status, notion_closed FROM topics").get() }, { notion_status: "Released", notion_closed: 1 });
});
