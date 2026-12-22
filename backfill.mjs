// One-shot import of what existed before the inbox started: open tickets the user is on, with recent mentions on them.
// Also seeds every ticket the user is on (closed included) for the poller, so later edits only raise what is new.
// Dry run by default; --apply writes the topics. Usage: node backfill.mjs [--days=30] [--apply]
import { backfillEvents, isClosed, title } from "./detect.mjs";
import { createNotion, loadEnv, openDb, seedPage, watchedDbs } from "./notion.mjs";

loadEnv();

const apply = process.argv.includes("--apply");
const days = Number(process.argv.find((a) => a.startsWith("--days="))?.slice(7) ?? 30);
const since = new Date(Date.now() - days * 86_400_000).toISOString();
const userId = process.env.NOTION_USER_ID;
const notion = createNotion();
const db = openDb();

const queryAll = async (dbId, filter) => {
  const pages = [];
  let cursor;
  do {
    const r = await notion(`databases/${dbId}/query`, { filter, page_size: 100, start_cursor: cursor });
    pages.push(...r.results);
    cursor = r.has_more ? r.next_cursor : undefined;
  } while (cursor && pages.length < 500);
  return pages;
};

const candidates = new Map();
for (const dbId of watchedDbs()) {
  let schema;
  try {
    schema = await notion(`databases/${dbId}`);
  } catch (e) {
    console.error(`skip ${dbId}: ${e.message.slice(0, 80)}`);
    continue;
  }
  const people = Object.entries(schema.properties).filter(([, p]) => p.type === "people").map(([name]) => ({ property: name, people: { contains: userId } }));
  const mine = people.length ? await queryAll(dbId, { or: people }) : [];
  for (const p of mine) candidates.set(p.id, p);
  console.error(`${schema.title.map((t) => t.plain_text).join("")}: ${mine.length} on you`);
}

const known = db.prepare("SELECT 1 FROM topics WHERE page_id = ?");
const found = [];
const seeds = [];
for (const page of candidates.values()) {
  const { results: comments } = await notion(`comments?block_id=${page.id}&page_size=100`);
  seeds.push({ page, comments });
  if (known.get(page.id) || isClosed(page)) continue;
  const events = backfillEvents({ page, comments, userId, since });
  if (events.length) found.push({ page, events });
}

for (const { page, events } of found) console.log(`${title(page)}\n  ${page.url}\n${events.map((e) => `  - ${e.detail}`).join("\n")}`);
console.log(`\n${found.length} topics, ${seeds.length} pages seeded for the poller${apply ? "" : " (dry run, --apply to write)"}`);

if (apply) {
  const now = new Date().toISOString();
  // A page already in the inbox keeps its topic (one per page).
  const insert = db.prepare("INSERT OR IGNORE INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'triaged', ?, ?)");
  db.exec("BEGIN");
  for (const { page, events } of found) {
    const kinds = [...new Set(events.map((e) => e.kind))].join(",");
    insert.run(page.id, title(page), page.url, kinds, events.map((e) => `${now} ${e.kind}: ${e.detail}`).join("\n"), now, now);
  }
  for (const { page, comments } of seeds) seedPage(db, page, comments);
  db.exec("COMMIT");
}
