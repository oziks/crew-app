// One-off: read the open tickets' pages again so their snapshot holds the parent relation (older snapshots did not),
// then fetch the parents' titles. Read only on Notion. Usage: node parents.mjs
import { snapshot, title } from "./detect.mjs";
import { createNotion, loadEnv, openDb, refreshParents, syncTopicStatus } from "./notion.mjs";

loadEnv();
const notion = createNotion();
const db = openDb();
const topics = db.prepare("SELECT page_id FROM topics WHERE page_id NOT LIKE 'pilot:%' AND (state NOT IN ('done', 'ignored') OR updated_at > datetime('now', '-30 days'))").all();
for (const { page_id: id } of topics) {
  try {
    const snap = snapshot(await notion(`pages/${id}`));
    db.prepare("INSERT INTO pages (id, snapshot) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET snapshot = excluded.snapshot").run(id, JSON.stringify(snap));
    syncTopicStatus(db, id, snap);
  } catch (e) {
    console.error(`${id}: ${e.message.slice(0, 80)}`);
  }
}
await refreshParents(db, notion, title, 200);
const n = db.prepare("SELECT count(*) AS n FROM topics WHERE parent_id IS NOT NULL").get().n;
console.log(`${topics.length} tickets read, ${n} with a parent`);
