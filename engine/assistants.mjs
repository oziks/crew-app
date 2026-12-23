// The user's assistant conversations: several, kept as long as they want, never ended by the clock. Each is an agent of
// kind 'assistant'; this table holds what the agents table does not: its title (the user's, or Crew's own) and the day its
// brief last went with a message. Archived = the agent ended; reopened, its next message resumes its session.
import { existsSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { userName } from "../config.mjs";

// The user as a stored value: agent_events' from (a message) and by (an answer), assistants.title_by. Kept as first
// written, so existing databases read the same.
export const USER_KEY = "morgan";

export const SCHEMA = `CREATE TABLE IF NOT EXISTS assistants (agent_id INTEGER PRIMARY KEY, title TEXT, title_by TEXT, briefed_on TEXT)`;

// The flag of the one-time migration below, in meta.
export const MIGRATED = "migration.assistants-reopened";

// Local day, as the brief is computed in the app: YYYY-MM-DD.
export const dayKey = (d = new Date()) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;

// Until now an assistant could not be archived: every ended one was ended by the day change, its session still there.
// Once, they come back as open conversations, after a copy of the database (backupDir, next to inbox.db). A database
// in memory (tests) gets no copy. Returns the agents reopened and the copy's path; nothing on a second run.
export const migrateAssistants = (db, { backupDir = null, stamp = new Date().toISOString().replace(/[:.]/g, "-") } = {}) => {
  db.exec(SCHEMA);
  if (db.prepare("SELECT v FROM meta WHERE k = ?").get(MIGRATED)) return { reopened: [], backup: null };
  const ids = db.prepare("SELECT id FROM agents WHERE host = 'engine' AND kind = 'assistant' AND status = 'ended' ORDER BY id").all().map((r) => r.id);
  let backup = null;
  const file = db.prepare("PRAGMA database_list").all().find((d) => d.name === "main")?.file;
  if (ids.length && file) {
    const dir = backupDir ?? join(dirname(file), "backups");
    mkdirSync(dir, { recursive: true });
    backup = join(dir, `inbox-${stamp}-before-assistants.db`);
    if (!existsSync(backup)) db.exec(`VACUUM INTO '${backup.replace(/'/g, "''")}'`);
  }
  db.exec("BEGIN");
  try {
    const reopen = db.prepare("UPDATE agents SET status = 'input' WHERE id = ?");
    for (const id of ids) reopen.run(id);
    db.prepare("INSERT INTO meta (k, v) VALUES (?, ?)").run(MIGRATED, JSON.stringify({ reopened: ids, backup, at: new Date().toISOString() }));
    db.exec("COMMIT");
  } catch (e) {
    db.exec("ROLLBACK");
    throw e;
  }
  return { reopened: ids, backup };
};

const cut = (s, n) => (s && s.length > n ? `${s.slice(0, n)}…` : s ?? "");

// A conversation said again in a few lines, for a fresh session when its own cannot be resumed (no model call): its
// last exchanges, the user's words and Crew's answers. who: the two names (a ticket agent's recap says « Agent »).
export const recap = (events, { turns = 12, who = [userName({ capital: true, fallback: "the user" }), "Crew"] } = {}) =>
  events.filter((e) => (e.type === "user" && e.data.from !== "crew") || e.type === "text")
    .slice(-turns)
    .map((e) => `${e.type === "user" ? who[0] : who[1]} : ${cut(String(e.data.text ?? "").replace(/\s+/g, " ").trim(), 600)}`)
    .join("\n");

// A title from Crew or from the user: one line, short.
export const cleanTitle = (t) => {
  const s = String(t ?? "").replace(/\s+/g, " ").trim().replace(/[.:;,]+$/, "");
  if (!s) throw Object.assign(new Error("empty title"), { status: 400 });
  return s.slice(0, 60);
};
