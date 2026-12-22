import assert from "node:assert/strict";
import { test } from "node:test";
import { adopt, create, createMany, pageIdFromUrl, resolveBase, similar, toBlocks } from "./new.mjs";
import { openDb } from "./notion.mjs";
import { createPoller } from "./poll.mjs";

const ME = "me-id";
const ID = "aaaabbbbccccddddeeeeffff00001111";
const page = (id, name = "Fix the export") => ({
  id,
  url: `https://www.notion.so/${id}`,
  created_time: "2026-12-13T09:00:00Z",
  last_edited_time: "2026-12-13T09:00:00Z",
  created_by: { id: ME },
  last_edited_by: { id: ME },
  parent: { database_id: "db1" },
  properties: {
    Title: { type: "title", title: [{ plain_text: name }] },
    Dev: { type: "people", people: [{ id: ME }] },
    Status: { type: "select", select: { name: "🔄 Coding" } },
  },
});
const fakeNotion = (calls, pages = {}) => async (path, body) => {
  calls.push([path, body]);
  if (path === "search") return { results: Object.values(pages), has_more: false };
  if (path.endsWith("/query")) return { results: Object.values(pages).filter((p) => p.parent.database_id === path.split("/")[1]) };
  if (path.startsWith("comments")) return { results: [{ id: "c1" }] };
  if (path === "databases/db1") return { properties: { Title: { type: "title" }, Dev: { type: "people" } } };
  if (path === "pages") return (pages[ID] = page(ID, body.properties.Title.title[0].text.content));
  return pages[path.split("/")[1]] ?? page(path.split("/")[1]);
};
const topics = (db) => db.prepare("SELECT id, page_id, title, state, kinds, notion_status, event_at = seen_at AS seen FROM topics").all().map((r) => ({ ...r }));

test("page id from Notion URLs", () => {
  assert.equal(pageIdFromUrl(`https://www.notion.so/acme/Cafe-fade-${ID}?pvs=4`), ID);
  assert.equal(pageIdFromUrl(`https://app.notion.com/p/${ID}`), ID);
  assert.equal(pageIdFromUrl(`https://www.notion.so/acme/99998888777766665555444433332222?v=aa&p=${ID}&pm=s`), ID);
  assert.equal(pageIdFromUrl("aaaabbbb-cccc-dddd-eeee-ffff00001111"), ID);
  assert.equal(pageIdFromUrl("Fix the export"), null);
});

test("adopt opens a read topic to do, with the Notion status, once", async () => {
  const db = openDb(":memory:");
  const r = await adopt({ db, notion: fakeNotion([]), url: `https://www.notion.so/x-${ID}`, now: "2026-12-13T10:00:00Z" });
  assert.deepEqual(topics(db), [{ id: r.id, page_id: ID, title: "Fix the export", state: "triaged", kinds: "manual", notion_status: "Coding", seen: 1 }]);
  const again = await adopt({ db, notion: fakeNotion([]), url: ID });
  assert.deepEqual([again.id, again.existed, topics(db).length], [r.id, true, 1]);
});

test("adopt on a ticket Alex closed brings its own topic back to do, never a second one", async () => {
  const db = openDb(":memory:");
  const r = await adopt({ db, notion: fakeNotion([]), url: ID, now: "2026-12-13T10:00:00Z" });
  db.prepare("UPDATE topics SET state = 'done'").run();
  const again = await adopt({ db, notion: fakeNotion([]), url: ID, now: "2026-12-14T10:00:00Z" });
  assert.deepEqual([again.id, again.existed, topics(db).length, topics(db)[0].state], [r.id, true, 1, "triaged"]);
});

test("create writes the ticket assigned to Alex, and the poller does not replay it", async () => {
  const db = openDb(":memory:");
  const calls = [];
  const pages = {};
  const notion = fakeNotion(calls, pages);
  const poll = createPoller({ db, notion, userId: ME, watchedDbs: ["db1"], squad: "Sales" });
  await poll(); // seeds the poller
  await create({ db, notion, dbId: "db1", title: " Fix the export ", userId: ME });
  assert.deepEqual(calls.find(([p]) => p === "pages")[1], {
    parent: { database_id: "db1" },
    properties: { Title: { title: [{ text: { content: "Fix the export" } }] }, Dev: { people: [{ id: ME }] } },
  });
  await poll();
  const [t] = topics(db);
  assert.deepEqual([topics(db).length, t.kinds, t.seen], [1, "manual", 1]);
  await assert.rejects(create({ db, notion, dbId: "db1", title: "  ", userId: ME }), /Titre vide/);
});

test("description to Notion blocks", () => {
  const blocks = toBlocks("Contexte\nsuite\n\n## Pistes\n- un\n* deux\n\nfin");
  assert.deepEqual(blocks.map((b) => [b.type, b[b.type].rich_text.map((r) => r.text.content).join("")]), [
    ["paragraph", "Contexte\nsuite"], ["heading_3", "Pistes"], ["bulleted_list_item", "un"], ["bulleted_list_item", "deux"], ["paragraph", "fin"],
  ]);
  assert.equal(toBlocks("x".repeat(4500))[0].paragraph.rich_text.length, 3);
  assert.deepEqual(toBlocks(""), []);
});

const BASES = [{ id: "db1", title: "Stories" }, { id: "db2", title: "Product Roadmap" }];

test("bases by id or name", () => {
  assert.equal(resolveBase(BASES, "roadmap").id, "db2");
  assert.equal(resolveBase(BASES, " Stories ").id, "db1");
  assert.equal(resolveBase(BASES, "db2").id, "db2");
  assert.throws(() => resolveBase(BASES, "Errors"), /Base inconnue « Errors » : Stories, Product Roadmap/);
});

test("similar ranks the base's open tickets by shared title words, with their inbox topic", async () => {
  const db = openDb(":memory:");
  const status = (p, name) => ({ ...p, properties: { ...p.properties, Status: { type: "select", select: { name } } } });
  const pages = {
    [ID]: page(ID, "Fix the export button"),
    b: page("b".repeat(32), "Export button settings"),
    f: page("f".repeat(32), "Export settings"), // one shared word: noise
    c: status(page("c".repeat(32), "Fix the export button crash"), "✅ Released"), // closed
    d: { ...page("d".repeat(32), "Fix the export button"), parent: { database_id: "db9" } }, // other base
    e: page("e".repeat(32), "Signals sprint"),
  };
  await adopt({ db, notion: fakeNotion([], pages), url: ID });
  const calls = [];
  const r = await similar({ db, notion: fakeNotion(calls, pages), dbId: "db1", title: "The export button crashes" });
  assert.deepEqual(r.map((x) => [x.title, x.inbox_topic]), [["Fix the export button", 1], ["Export button settings", null]]);
  assert.deepEqual(calls.find(([p]) => p.endsWith("/query"))[1].filter.or.map((f) => f.title.contains), ["export", "button", "crashes"]);
  assert.deepEqual(await similar({ db, notion: fakeNotion([], pages), dbId: "db1", title: "a b" }), []);
});

test("createMany creates each ticket with its description, and reports a failing one without stopping", async () => {
  const db = openDb(":memory:");
  const calls = [];
  const results = await createMany({
    db, notion: fakeNotion(calls), bases: BASES, userId: ME,
    tickets: [{ base: "Errors", title: "Nope" }, { base: "stories", title: "Fix the export", description: "- step one" }],
  });
  assert.deepEqual(results, [
    { ok: false, title: "Nope", error: "Base inconnue « Errors » : Stories, Product Roadmap." },
    { ok: true, base: "Stories", topic: 1, title: "Fix the export", url: `https://www.notion.so/${ID}` },
  ]);
  assert.equal(calls.find(([p]) => p === "pages")[1].children[0].bulleted_list_item.rich_text[0].text.content, "step one");
  assert.match(db.prepare("SELECT log FROM topics").get().log, /Créé depuis une conversation/);
});
