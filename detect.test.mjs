import assert from "node:assert/strict";
import { test } from "node:test";
import { backfillEvents, detect, notionStatus, snapshot } from "./detect.mjs";

const ME = "me-id";
const page = (props, extra = {}) => ({
  id: "p1",
  created_time: "2026-12-11T10:00:00Z",
  created_by: { id: "someone" },
  parent: { database_id: "db-1" },
  properties: { Name: { type: "title", title: [{ plain_text: "W1 bug" }] }, ...props },
  ...extra,
});
const people = (...ids) => ({ type: "people", people: ids.map((id) => ({ id })) });
const status = (name) => ({ type: "status", status: { name } });
const kinds = (r) => r.events.map((e) => e.kind);

test("assignment to Alex on a known page", () => {
  const prev = snapshot(page({ Dev: people("other") }));
  assert.deepEqual(kinds(detect({ page: page({ Dev: people("other", ME) }), prev, userId: ME })), ["assigned"]);
});

test("status change only on Alex's tickets", () => {
  const prev = snapshot(page({ Dev: people(ME), Lifecycle: status("🥊 Backlog") }));
  assert.deepEqual(kinds(detect({ page: page({ Dev: people(ME), Lifecycle: status("🔨 Ongoing") }), prev, userId: ME })), ["status"]);
  const prevOther = snapshot(page({ Dev: people("x"), Lifecycle: status("🥊 Backlog") }));
  assert.deepEqual(kinds(detect({ page: page({ Dev: people("x"), Lifecycle: status("🔨 Ongoing") }), prev: prevOther, userId: ME })), []);
});

test("mention in a comment anywhere, plain comment only on Alex's tickets, own comments ignored", () => {
  const mention = { created_by: { id: "x" }, rich_text: [{ type: "mention", plain_text: "@Alex", mention: { user: { id: ME } } }] };
  const plain = { created_by: { id: "x" }, rich_text: [{ type: "text", plain_text: "ping" }] };
  const own = { created_by: { id: ME }, rich_text: [{ type: "text", plain_text: "done" }] };
  const prev = snapshot(page({ Dev: people("x") }));
  assert.deepEqual(kinds(detect({ page: page({ Dev: people("x") }), prev, comments: [mention, plain, own], userId: ME })), ["mention"]);
  const prevMine = snapshot(page({ Dev: people(ME) }));
  assert.deepEqual(kinds(detect({ page: page({ Dev: people(ME) }), prev: prevMine, comments: [plain, own], userId: ME })), ["comment"]);
});

test("new ticket only for Alex's squad, in watched databases, after the last poll", () => {
  const squad = (...names) => ({ type: "multi_select", multi_select: names.map((name) => ({ name })) });
  const ours = page({ Dev: people(), Squad: squad("My team") });
  const since = "2026-12-11T09:00:00Z";
  const run = (p, opts = {}) => kinds(detect({ page: p, userId: ME, watchedDbs: ["db1"], since, squad: "My team", ...opts }));
  assert.deepEqual(run(ours), ["new_ticket"]);
  assert.deepEqual(run(page({ Dev: people(), Squad: squad("Other") })), []);
  assert.deepEqual(run(page({ Dev: people() })), []);
  assert.deepEqual(run(ours, { watchedDbs: ["other"] }), []);
  assert.deepEqual(run(ours, { since: "2026-12-11T11:00:00Z" }), []);
});

const select = (name) => ({ type: "select", select: { name } });
const comment = (by, at, mentioned) => ({
  created_by: { id: by },
  created_time: at,
  rich_text: [{ type: "mention", plain_text: "@x", mention: { user: { id: mentioned } } }],
});
const SINCE = "2026-11-12T00:00:00Z";
const backfill = (props, comments) => backfillEvents({ page: page(props), comments, userId: ME, since: SINCE }).map((e) => e.kind);

test("backfill keeps an open ticket Alex is on, with its status", () => {
  const [e] = backfillEvents({ page: page({ Dev: people(ME), Status: select("🔄 Coding") }), userId: ME, since: SINCE });
  assert.equal(e.kind, "assigned");
  assert.match(e.detail, /Dev.*Status : 🔄 Coding/);
});

test("backfill skips closed tickets, whatever the main status property", () => {
  assert.deepEqual(backfill({ Dev: people(ME), Status: select("✅ Released") }), []);
  assert.deepEqual(backfill({ Owners: people(ME), Lifecycle: select("Archived Success") }), []);
  assert.deepEqual(backfill({ Dev: people(ME), Status: status("Will not do") }), []);
  assert.deepEqual(backfill({ Dev: people(ME), Status: status("next deploy") }), []);
  assert.deepEqual(backfill({ Dev: people(ME), Status: status("To verify") }), []);
});

test("backfill ignores a closed side status like Design Status", () => {
  assert.deepEqual(backfill({ Dev: people(ME), "Design Status": status("Finished") }), ["assigned"]);
});

test("backfill keeps recent mentions by others only", () => {
  const comments = [
    comment("other", "2026-12-01T10:00:00Z", ME),
    comment("other", "2026-10-01T10:00:00Z", ME),
    comment(ME, "2026-12-01T10:00:00Z", ME),
    comment("other", "2026-12-01T10:00:00Z", "someone-else"),
  ];
  assert.deepEqual(backfill({ Dev: people("other") }, comments), ["mention"]);
});

test("a ticket Alex created and is on opens a silent topic, only in watched databases", () => {
  const own = page({ Dev: people(ME), Owners: people(ME) }, { created_by: { id: ME }, parent: { database_id: "db1" } });
  const r = detect({ page: own, userId: ME, watchedDbs: ["db1"] });
  assert.deepEqual(r.events, [{ kind: "assigned", detail: "Créé par toi, tu es dessus (Dev, Owners)", silent: true }]);
  assert.deepEqual(kinds(detect({ page: own, userId: ME, watchedDbs: ["other"] })), []);
  assert.deepEqual(kinds(detect({ page: page({ Dev: people("x") }, { created_by: { id: ME } }), userId: ME })), []);
});

test("Alex's own edits: their status change raises nothing, assigning themselves is silent", () => {
  const prev = snapshot(page({ Dev: people(ME), Status: status("In progress") }));
  const solvedByMe = page({ Dev: people(ME), Status: status("Solved") }, { last_edited_by: { id: ME } });
  assert.deepEqual(kinds(detect({ page: solvedByMe, prev, userId: ME })), []);
  const solvedByOther = page({ Dev: people(ME), Status: status("Solved") }, { last_edited_by: { id: "pm" } });
  assert.deepEqual(kinds(detect({ page: solvedByOther, prev, userId: ME })), ["status"]);

  const prevOther = snapshot(page({ Dev: people("x") }));
  const selfAssigned = detect({ page: page({ Dev: people("x", ME) }, { last_edited_by: { id: ME } }), prev: prevOther, userId: ME });
  assert.deepEqual(selfAssigned.events.map((e) => [e.kind, Boolean(e.silent)]), [["assigned", true]]);
});

test("notionStatus: Status else Lifecycle, emoji stripped, closing values flagged", () => {
  assert.deepEqual(notionStatus(snapshot(page({ Lifecycle: status("💻 In Code Review") }))), { status: "In Code Review", closed: false });
  assert.deepEqual(notionStatus(snapshot(page({ Status: status("Solved") }))), { status: "Solved", closed: true });
  assert.deepEqual(notionStatus(snapshot(page({ Dev: people(ME) }))), { status: null, closed: false });
});

test("the snapshot keeps the parent relation, and parentOf reads it", async () => {
  const { snapshot, parentOf } = await import("./detect.mjs");
  const snap = snapshot({ properties: { "élément parent": { type: "relation", relation: [{ id: "p1" }] }, Children: { type: "relation", relation: [] } } });
  assert.equal(parentOf(snap), "p1");
  assert.equal(parentOf(snapshot({ properties: {} })), null);
});

test("who made a change rides along with its event: the last editor, a comment's author", () => {
  const people = (ids) => ({ type: "people", people: ids.map((id) => ({ id })) });
  const page = { id: "p", properties: { Dev: people(["me"]), Status: { type: "status", status: { name: "Code review" } } }, last_edited_by: { id: "vince" } };
  const prev = { Dev: { type: "people", value: ["me"] }, Status: { type: "status", value: "In progress" } };
  const { events } = detect({ page, prev, userId: "me", comments: [{ id: "c", created_by: { id: "ana" }, rich_text: [{ plain_text: "vu" }] }] });
  assert.deepEqual(events.map((e) => [e.kind, e.by]), [["status", "vince"], ["comment", "ana"]]);
});
