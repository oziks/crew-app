import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { applyConfig } from "./config.mjs";
import { ui } from "./engine/texts.mjs";
import { isProgress, notionStatus, parentOf, snapshot } from "./detect.mjs";

const token = () =>
  process.env.NOTION_TOKEN ?? execFileSync("security", ["find-generic-password", "-s", "notion-inbox", "-w"], { encoding: "utf8" }).trim();

// method: GET without a body, POST with one, unless given (PATCH to update a page).
export const createNotion = (secret = token()) => async (path, body, method = body ? "POST" : "GET") => {
  for (let attempt = 0; attempt < 3; attempt++) {
    let res;
    try {
      res = await fetch(`https://api.notion.com/v1/${path}`, {
        method,
        headers: { Authorization: `Bearer ${secret}`, "Notion-Version": "2022-06-28", "Content-Type": "application/json" },
        body: body ? JSON.stringify(body) : undefined,
      });
    } catch (e) {
      // Network blip (ECONNRESET…): a long backfill makes hundreds of calls, one reset must not abort it.
      if (attempt === 2) throw e;
      await new Promise((r) => setTimeout(r, 1000 * (attempt + 1)));
      continue;
    }
    if (res.status === 429) {
      await new Promise((r) => setTimeout(r, Number(res.headers.get("retry-after") ?? 1) * 1000));
      continue;
    }
    if (!res.ok) throw new Error(`Notion ${path}: ${res.status} ${(await res.text()).slice(0, 200)}`);
    return res.json();
  }
  throw new Error(`Notion ${path}: rate limited`);
};

// Config (user id, watched databases, squad, repo…) lives in ~/.notion-inbox/config.json (config.mjs). An older setup
// kept it in .mcp.json's env, still read after the file.
export const loadEnv = () => {
  applyConfig();
  const mcp = new URL(".mcp.json", import.meta.url);
  if (!existsSync(mcp)) return;
  const env = JSON.parse(readFileSync(mcp, "utf8")).mcpServers?.["notion-inbox"]?.env ?? {};
  for (const [k, v] of Object.entries(env)) process.env[k] ??= v;
};

// NOTION_INBOX_DB points everything at another DB, to test without touching the real inbox.
const defaultDbPath = () => {
  if (process.env.NOTION_INBOX_DB) return process.env.NOTION_INBOX_DB;
  const dir = join(homedir(), ".notion-inbox");
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  return join(dir, "inbox.db");
};

export const openDb = (path = defaultDbPath()) => {
  const db = new DatabaseSync(path);
  // Every Claude session runs its own MCP server on this file: readers must not block on a writer, writers wait their turn.
  db.exec("PRAGMA busy_timeout = 5000; PRAGMA journal_mode = WAL;");
  db.exec(`
    CREATE TABLE IF NOT EXISTS pages (id TEXT PRIMARY KEY, snapshot TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS comments_seen (id TEXT PRIMARY KEY);
    CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);
    CREATE TABLE IF NOT EXISTS topics (
      id INTEGER PRIMARY KEY AUTOINCREMENT, page_id TEXT NOT NULL, title TEXT, url TEXT,
      kinds TEXT NOT NULL, log TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'new',
      created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS agents (
      id INTEGER PRIMARY KEY AUTOINCREMENT, topic_id INTEGER, kind TEXT NOT NULL,
      session_id TEXT NOT NULL, window_id TEXT, started_at TEXT NOT NULL);
    -- PRs the inbox agents opened (the engine, on gh pr create), kept as the ticket's context.
    -- Authors the user muted from the pane (M): their new tickets go straight to ignored. example: a title, to recognise them.
    CREATE TABLE IF NOT EXISTS summaries (
      topic_id INTEGER PRIMARY KEY, text TEXT NOT NULL, since TEXT, upto TEXT, at TEXT NOT NULL);
    -- The user's own context on a ticket (local, never sent to Notion): added to every agent started on it.
    CREATE TABLE IF NOT EXISTS topic_notes (topic_id INTEGER PRIMARY KEY, text TEXT NOT NULL, at TEXT NOT NULL);
    -- A reminder the user set on a ticket (engine/reminders.mjs): date (due_at) or prod (its merged PRs in production).
    CREATE TABLE IF NOT EXISTS reminders (topic_id INTEGER PRIMARY KEY, kind TEXT NOT NULL, due_at TEXT, text TEXT NOT NULL DEFAULT '',
      created_at TEXT NOT NULL, fired_at TEXT);
    CREATE TABLE IF NOT EXISTS people (id TEXT PRIMARY KEY, name TEXT, checked_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS muted_authors (id TEXT PRIMARY KEY, example TEXT, muted_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS prs (
      url TEXT PRIMARY KEY, number INTEGER NOT NULL, topic_id INTEGER NOT NULL, agent_id INTEGER,
      created_at TEXT NOT NULL);
  `);
  migrate(db);
  mergeDuplicateTopics(db);
  return db;
};

const columns = (db, table) => db.prepare(`PRAGMA table_info(${table})`).all().map((c) => c.name);

// Unread (a Notion event since the user last acted on the topic in the pane) is kept apart from the state
// (triaged = to do, doing, done, ignored). 'new' used to mean both: its topics become triaged + unread.
const migrate = (db) => {
  // An agent may have no ticket (one that drafts tickets from a summary): topic_id drops NOT NULL. SQLite cannot alter a
  // column, so the table is copied, every row and id kept.
  const topicCol = db.prepare("PRAGMA table_info(agents)").all().find((c) => c.name === "topic_id");
  if (topicCol?.notnull) {
    const cols = columns(db, "agents");
    const extra = ["status", "status_at", "host", "cwd"].filter((c) => cols.includes(c));
    const list = ["id", "topic_id", "kind", "session_id", "window_id", "started_at", ...extra].join(", ");
    db.exec(`BEGIN;
      CREATE TABLE agents_new (
        id INTEGER PRIMARY KEY AUTOINCREMENT, topic_id INTEGER, kind TEXT NOT NULL,
        session_id TEXT NOT NULL, window_id TEXT, started_at TEXT NOT NULL${extra.map((c) => `, ${c} TEXT`).join("")});
      INSERT INTO agents_new (${list}) SELECT ${list} FROM agents;
      DROP TABLE agents;
      ALTER TABLE agents_new RENAME TO agents;
      COMMIT;`);
  }
  if (!columns(db, "topics").includes("seen_at")) {
    db.exec(`
      ALTER TABLE topics ADD COLUMN event_at TEXT;
      ALTER TABLE topics ADD COLUMN seen_at TEXT;
      ALTER TABLE topics ADD COLUMN last_kind TEXT;
      UPDATE topics SET event_at = updated_at,
        seen_at = CASE state WHEN 'new' THEN NULL ELSE updated_at END,
        last_kind = replace(kinds, rtrim(kinds, replace(kinds, ',', '')), ''),
        state = CASE state WHEN 'new' THEN 'triaged' ELSE state END;
    `);
  }
  // Agent status, written by the engine: working | input (needs the user) | ended.
  if (!columns(db, "agents").includes("status")) {
    db.exec("ALTER TABLE agents ADD COLUMN status TEXT; ALTER TABLE agents ADD COLUMN status_at TEXT;");
  }
  // Who created the page.
  if (!columns(db, "topics").includes("creator")) db.exec("ALTER TABLE topics ADD COLUMN creator TEXT;");
  // The ticket's current Notion status, shown in the pane (a closing one hints at D). Filled from the snapshots.
  // Agents the IDE engine runs (engine/), next to the Rex tabs: host 'engine', their worktree, and their transcript.
  if (!columns(db, "agents").includes("host")) db.exec("ALTER TABLE agents ADD COLUMN host TEXT; ALTER TABLE agents ADD COLUMN cwd TEXT;");
  // A pilot works through a queue of tickets with one child agent each (parent_id: the pilot's agent id).
  if (!columns(db, "agents").includes("parent_id")) db.exec("ALTER TABLE agents ADD COLUMN parent_id INTEGER");
  db.exec(`CREATE TABLE IF NOT EXISTS pilots (agent_id INTEGER PRIMARY KEY, name TEXT NOT NULL, query TEXT,
      parallel INTEGER NOT NULL DEFAULT 1, paused INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE IF NOT EXISTS pilot_items (pilot_id INTEGER NOT NULL, topic_id INTEGER NOT NULL, pos INTEGER NOT NULL,
      state TEXT NOT NULL DEFAULT 'todo', child_id INTEGER, note TEXT, PRIMARY KEY (pilot_id, topic_id));`);
  // The pilot's plan: each ticket's wave, the code it should touch (JSON list of paths) and the ticket it builds on.
  // A pilot is a ticket of the inbox too: its own topic (page_id "pilot:<agent id>", no Notion page), same rules.
  if (!columns(db, "pilots").includes("topic_id")) db.exec("ALTER TABLE pilots ADD COLUMN topic_id INTEGER");
  if (!columns(db, "pilot_items").includes("area")) {
    db.exec("ALTER TABLE pilot_items ADD COLUMN area TEXT; ALTER TABLE pilot_items ADD COLUMN wave INTEGER; ALTER TABLE pilot_items ADD COLUMN after_topic INTEGER;");
  }
  db.exec(`CREATE TABLE IF NOT EXISTS agent_events (
    agent_id INTEGER NOT NULL, seq INTEGER NOT NULL, type TEXT NOT NULL, data TEXT NOT NULL, at TEXT NOT NULL,
    PRIMARY KEY (agent_id, seq));`);
  // PR status: read by the engine from GitHub (engine/prs.mjs), and live from a PR watch loop (ticket-action.sh pr-event).
  if (!columns(db, "prs").includes("state")) {
    db.exec(`ALTER TABLE prs ADD COLUMN state TEXT; ALTER TABLE prs ADD COLUMN draft INTEGER NOT NULL DEFAULT 0;
      ALTER TABLE prs ADD COLUMN checks TEXT; ALTER TABLE prs ADD COLUMN review TEXT; ALTER TABLE prs ADD COLUMN checked_at TEXT;
      ALTER TABLE prs ADD COLUMN loop_at TEXT; ALTER TABLE prs ADD COLUMN loop_event TEXT;`);
  }
  if (!columns(db, "prs").includes("title")) db.exec("ALTER TABLE prs ADD COLUMN title TEXT;");
  if (!columns(db, "prs").includes("head")) db.exec("ALTER TABLE prs ADD COLUMN head TEXT;");
  // The newest review or comment someone else left on the PR (engine/prs.mjs): "" once read with none, so the next one wakes.
  if (!columns(db, "prs").includes("feedback_at")) db.exec("ALTER TABLE prs ADD COLUMN feedback_at TEXT;");
  // The PR's last change seen (engine/prs.mjs): when, and what (opened, ready, merged, closed, ci_red, ci_green,
  // approved, changes, feedback:<who>), for the inbox's « Dernière action ».
  if (!columns(db, "prs").includes("event_at")) db.exec("ALTER TABLE prs ADD COLUMN event_at TEXT; ALTER TABLE prs ADD COLUMN event TEXT;");
  // A PR event told to a ticket's agent (engine ciRed, ciGreen, prFeedback): once per PR and key. A red CI's key is its
  // head commit; a green one's "green:<sha>"; a review or comment's "feedback:<its time>".
  db.exec("CREATE TABLE IF NOT EXISTS ci_told (url TEXT NOT NULL, sha TEXT NOT NULL, agent_id INTEGER NOT NULL, at TEXT NOT NULL, PRIMARY KEY (url, sha));");
  // The ticket's parent (its Notion parent relation) and that page's title, to search and show by parent.
  if (!columns(db, "topics").includes("parent_id")) {
    db.exec("ALTER TABLE topics ADD COLUMN parent_id TEXT; ALTER TABLE topics ADD COLUMN parent_title TEXT;");
  }
  if (!columns(db, "topics").includes("notion_status")) {
    db.exec("ALTER TABLE topics ADD COLUMN notion_status TEXT; ALTER TABLE topics ADD COLUMN notion_closed INTEGER NOT NULL DEFAULT 0;");
    for (const { id, snapshot: snap } of db.prepare("SELECT id, snapshot FROM pages WHERE id IN (SELECT page_id FROM topics)").all()) {
      syncTopicStatus(db, id, JSON.parse(snap));
    }
  }
};

// One topic per Notion page. Before 2026-12-22 an event on a closed topic opened another: each page's topics fold into
// its first (logs end to end, kinds merged, PRs, agents, pilots and notes moved over), which takes the latest one's state,
// read marks and status; then a unique index on page_id. Once, in a transaction (the poller and the engine both open).
export const mergeDuplicateTopics = (db) => {
  db.exec("BEGIN IMMEDIATE");
  try {
    if (db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'topics_page'").get()) {
      db.exec("COMMIT");
      return 0;
    }
    let folded = 0;
    const pages = db.prepare("SELECT page_id FROM topics GROUP BY page_id HAVING count(*) > 1").all();
    for (const { page_id: pageId } of pages) {
      const all = db.prepare("SELECT * FROM topics WHERE page_id = ? ORDER BY id").all(pageId);
      const [keep, latest] = [all[0], all.at(-1)];
      const dups = all.slice(1).map((t) => t.id);
      const kinds = [...new Set(all.flatMap((t) => t.kinds.split(",")))].join(",");
      db.prepare(`UPDATE topics SET title = ?, url = ?, kinds = ?, log = ?, state = ?, last_kind = ?, event_at = ?, seen_at = ?,
          updated_at = ?, notion_status = ?, notion_closed = ? WHERE id = ?`)
        .run(latest.title, latest.url, kinds, all.map((t) => t.log).join("\n"), latest.state, latest.last_kind, latest.event_at,
          latest.seen_at, latest.updated_at, latest.notion_status, latest.notion_closed, keep.id);
      for (const dup of dups) {
        for (const table of ["agents", "prs"]) db.prepare(`UPDATE ${table} SET topic_id = ? WHERE topic_id = ?`).run(keep.id, dup);
        // Keyed by topic: the kept topic's own wins, else the newest duplicate's moves over.
        for (const table of ["pilot_items", "reminders", "topic_notes", "summaries"]) {
          db.prepare(`UPDATE OR IGNORE ${table} SET topic_id = ? WHERE topic_id = ?`).run(keep.id, dup);
          db.prepare(`DELETE FROM ${table} WHERE topic_id = ?`).run(dup);
        }
        db.prepare("DELETE FROM topics WHERE id = ?").run(dup);
        folded++;
      }
    }
    db.exec("CREATE UNIQUE INDEX topics_page ON topics (page_id)");
    db.exec("COMMIT");
    return folded;
  } catch (e) {
    db.exec("ROLLBACK");
    throw e;
  }
};

export const syncTopicStatus = (db, pageId, snap) => {
  const { status, closed } = notionStatus(snap);
  db.prepare("UPDATE topics SET notion_status = ?, notion_closed = ? WHERE page_id = ?").run(status, closed ? 1 : 0, pageId);
  // A new parent drops the old title; refreshParents fetches the new one.
  db.prepare(`UPDATE topics SET parent_title = CASE WHEN parent_id IS ?1 THEN parent_title END, parent_id = ?1 WHERE page_id = ?2`)
    .run(parentOf(snap), pageId);
};

// A page's status set in Notion (prop: its status property, of type status or select), then in the local snapshot and
// topic, so the inbox shows it at once; the poller's next read finds the same value. With assignPage, the only writes
// Crew makes to Notion.
export const setPageStatus = async (db, notion, { pageId, prop, type, name }) => {
  if (!["status", "select"].includes(type)) throw new Error(`${prop}: not a status or select property (${type})`);
  await notion(`pages/${pageId}`, { properties: { [prop]: { [type]: { name } } } }, "PATCH");
  const row = db.prepare("SELECT snapshot FROM pages WHERE id = ?").get(pageId);
  if (row) {
    const snap = JSON.parse(row.snapshot);
    snap[prop] = { type, value: name };
    db.prepare("UPDATE pages SET snapshot = ? WHERE id = ?").run(JSON.stringify(snap), pageId);
  }
  // The topic's status, whatever the property's name (the snapshot's own reading knows only Status and Lifecycle).
  const { status, closed } = notionStatus({ Status: { type, value: name } });
  db.prepare("UPDATE topics SET notion_status = ?, notion_closed = ? WHERE page_id = ?").run(status, closed ? 1 : 0, pageId);
};

// The people property a ticket is assigned through: Dev (the databases new.mjs creates tickets in), else the one
// people property named like an assignee, else the page's only people property. Null when none or ambiguous.
export const assigneeProp = (properties = {}) => {
  const people = Object.entries(properties).filter(([, p]) => p?.type === "people").map(([name]) => name);
  if (people.includes("Dev")) return "Dev";
  const named = people.filter((n) => /assign|owner|\bdevs?\b|developer|responsable/i.test(n));
  if (named.length === 1) return named[0];
  return people.length === 1 ? people[0] : null;
};

// The user added to a ticket's assignee property, the people already on it kept, then in the local snapshot. Nothing
// written when they are already on it. The snapshot moves with it, so the poller has nothing to replay.
export const assignPage = async (db, notion, { pageId, userId }) => {
  if (!userId) throw new Error(ui("NOTION_USER_ID manquant", "NOTION_USER_ID missing"));
  const page = await notion(`pages/${pageId}`);
  const prop = assigneeProp(page.properties);
  if (!prop) {
    const people = Object.entries(page.properties ?? {}).filter(([, p]) => p?.type === "people").map(([n]) => n);
    throw new Error(people.length ? ui(`propriété d'assignation ambiguë (${people.join(", ")})`, `ambiguous assignee property (${people.join(", ")})`)
      : ui("pas de propriété people sur ce ticket", "no people property on this ticket"));
  }
  const bare = (id) => String(id).replaceAll("-", "");
  const ids = (page.properties[prop].people ?? []).map((p) => p.id);
  if (ids.some((id) => bare(id) === bare(userId))) return { prop, changed: false };
  const next = [...ids, userId];
  await notion(`pages/${pageId}`, { properties: { [prop]: { people: next.map((id) => ({ id })) } } }, "PATCH");
  const row = db.prepare("SELECT snapshot FROM pages WHERE id = ?").get(pageId);
  if (row) {
    const snap = JSON.parse(row.snapshot);
    snap[prop] = { type: "people", value: next };
    db.prepare("UPDATE pages SET snapshot = ? WHERE id = ?").run(JSON.stringify(snap), pageId);
  }
  return { prop, changed: true };
};

// Titles of parent pages not known yet (one Notion read each), at most limit per call.
export const refreshParents = async (db, notion, titleOf, limit = 20) => {
  const ids = db.prepare("SELECT DISTINCT parent_id FROM topics WHERE parent_id IS NOT NULL AND parent_title IS NULL LIMIT ?").all(limit);
  for (const { parent_id: id } of ids) {
    try {
      const t = titleOf(await notion(`pages/${id}`));
      db.prepare("UPDATE topics SET parent_title = ? WHERE parent_id = ?").run(t, id);
    } catch { /* no access to that page: stays untitled, tried again next poll */ }
  }
};

// Names of the people on tickets (creator and people properties) not known yet, one Notion read each, at most limit
// per call. A user Notion will not show is kept nameless and tried again after a week.
export const refreshPeople = async (db, notion, limit = 30) => {
  const ids = db.prepare(`
    WITH ids AS (SELECT creator AS id FROM topics WHERE creator IS NOT NULL
      UNION SELECT u.value FROM topics t JOIN pages pg ON pg.id = t.page_id, json_each(pg.snapshot) p, json_each(p.value, '$.value') u
        WHERE json_extract(p.value, '$.type') = 'people')
    SELECT id FROM ids WHERE id NOT IN (SELECT id FROM people WHERE name IS NOT NULL OR checked_at > datetime('now', '-7 days')) LIMIT ?`).all(limit);
  const save = db.prepare("INSERT INTO people (id, name, checked_at) VALUES (?, ?, datetime('now')) ON CONFLICT(id) DO UPDATE SET name = excluded.name, checked_at = excluded.checked_at");
  for (const { id } of ids) {
    let name = null;
    try { name = (await notion(`users/${id}`)).name || null; } catch { /* no access: nameless for now */ }
    save.run(id, name);
  }
  return ids.length;
};

export const isMutedAuthor = (db, id) => Boolean(id && db.prepare("SELECT 1 FROM muted_authors WHERE id = ?").get(id));

// SQL condition, on a topics row aliased t: a Notion event the user has not acted on yet.
export const UNREAD = "(t.event_at IS NOT NULL AND (t.seen_at IS NULL OR t.event_at > t.seen_at))";

// A Notion page has one topic, whatever its state: its page id is unique (openDb).
export const topicOfPage = (db, pageId) => db.prepare("SELECT * FROM topics WHERE page_id = ?").get(pageId) ?? null;

// Store a batch of Notion events on the page's topic, or open one. The state is kept: a new comment on a ticket in
// progress leaves it in progress, only unread. A batch of silent events opens a topic already read, and is only logged
// on an existing one. On a topic the user closed (done, ignored): a batch that only moves the ticket on (next deploy,
// solved…) is logged; anything new (a comment, a mention, an assignment, a reopening) brings that same topic back to
// do, unread, with its history, PRs and agents. state opens the topic elsewhere than to do (ignored, for a muted
// author): such a batch never reopens a closed one.
// A log line: "<time> <kind>: <detail>", or "<time> <kind>@<who>: <detail>" when who made it is known (a name).
export const logLine = (now, e) => `${now} ${e.kind}${e.who ? `@${String(e.who).replace(/[:\n]/g, " ").trim()}` : ""}: ${e.detail}`;

// Notion user id → name, from the people table, else one Notion read kept there. null: unknown.
export const personName = async (db, notion, id) => {
  if (!id) return null;
  const row = db.prepare("SELECT name, checked_at FROM people WHERE id = ?").get(id);
  if (row?.name) return row.name;
  if (row) return null; // tried already: refreshPeople tries again after a week
  let name = null;
  try { name = (await notion(`users/${id}`)).name || null; } catch { /* no access */ }
  db.prepare("INSERT INTO people (id, name, checked_at) VALUES (?, ?, datetime('now')) ON CONFLICT(id) DO UPDATE SET name = excluded.name, checked_at = excluded.checked_at").run(id, name);
  return name;
};

export const recordTopic = (db, { page, title, url, events, now, state = "triaged" }) => {
  const lines = events.map((e) => logLine(now, e)).join("\n");
  const kinds = [...new Set(events.map((e) => e.kind))];
  const last = events.at(-1).kind;
  const silent = events.every((e) => e.silent);
  const topic = topicOfPage(db, page.id);
  if (topic) {
    const closed = ["done", "ignored"].includes(topic.state);
    const quiet = silent || (closed && (state !== "triaged" || events.every((e) => e.silent || isProgress(e))));
    if (quiet) {
      db.prepare("UPDATE topics SET log = ?, updated_at = ? WHERE id = ?").run(`${topic.log}\n${lines}`, now, topic.id);
      return topic.id;
    }
    const merged = [...new Set([...topic.kinds.split(","), ...kinds])].join(",");
    db.prepare("UPDATE topics SET kinds = ?, log = ?, last_kind = ?, event_at = ?, updated_at = ?, state = ? WHERE id = ?").run(
      merged, `${topic.log}\n${lines}`, last, now, now, closed ? "triaged" : topic.state, topic.id);
    return topic.id;
  }
  const r = db
    .prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, last_kind, event_at, seen_at, creator, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
    .run(page.id, title, url, kinds.join(","), lines, state, last, now, silent ? now : null, page.created_by?.id ?? null, now, now);
  return Number(r.lastInsertRowid);
};

export const watchedDbs = () =>
  (process.env.NOTION_WATCHED_DBS ?? "").split(",").map((s) => s.trim().replaceAll("-", "")).filter(Boolean);

// Mark a page as known to the poller: its current snapshot and every existing comment. Without it, the first edit
// after a backfill makes the poller see the page as new and replay "assigned" plus all its old comments.
// Never overwrites a snapshot the poller already took.
export const seedPage = (db, page, comments) => {
  db.prepare("INSERT INTO pages (id, snapshot) VALUES (?, ?) ON CONFLICT(id) DO NOTHING").run(page.id, JSON.stringify(snapshot(page)));
  const seen = db.prepare("INSERT OR IGNORE INTO comments_seen (id) VALUES (?)");
  for (const c of comments) seen.run(c.id);
};

// Comments the poller has not seen yet, marked seen as they are returned.
export const freshComments = (db, comments) => {
  const seen = db.prepare("SELECT 1 FROM comments_seen WHERE id = ?");
  const mark = db.prepare("INSERT OR IGNORE INTO comments_seen (id) VALUES (?)");
  const fresh = comments.filter((c) => !seen.get(c.id));
  for (const c of fresh) mark.run(c.id);
  return fresh;
};
