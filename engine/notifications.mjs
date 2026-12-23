// Every notification the user is sent, in one journal (who sent it, to where, and whether it went), and who sends them.
// Crew (the app) holds the rule of what waits on the user, so it notifies when a ticket enters À moi; it says it is alive
// every minute. While it is, the poller and the reminders log what they would have said and show nothing, so nothing
// comes twice; when Crew is not running, they notify on their own, as before.
import { execFile } from "node:child_process";

export const SCHEMA = `CREATE TABLE IF NOT EXISTS notifications (id INTEGER PRIMARY KEY AUTOINCREMENT, at TEXT NOT NULL,
  source TEXT NOT NULL, topic_ids TEXT NOT NULL DEFAULT '[]', title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '',
  mac TEXT NOT NULL, phone INTEGER NOT NULL DEFAULT 0)`;

const ALIVE_MS = 3 * 60_000;

export const osascript = (title, body) => new Promise((resolve, reject) =>
  execFile("osascript", ["-e", "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run", title, body],
    { timeout: 10_000 }, (err) => (err ? reject(err) : resolve())));

// What set a notification off, for the ticket's history (its mark under that step): an agent and the moment of its
// conversation (agent_id, seq), else the event's time (event_at: a Notion event's, a reminder's).
const migrate = (db) => {
  const cols = db.prepare("SELECT name FROM pragma_table_info('notifications')").all().map((c) => c.name);
  if (!cols.includes("agent_id")) {
    db.exec("ALTER TABLE notifications ADD COLUMN agent_id INTEGER; ALTER TABLE notifications ADD COLUMN seq INTEGER; ALTER TABLE notifications ADD COLUMN event_at TEXT;");
  }
};

export const createNotifications = (db, { now = () => Date.now() } = {}) => {
  db.exec(SCHEMA);
  migrate(db);
  const iso = () => new Date(now()).toISOString();

  const log = ({ source, topicIds = [], title, body = "", mac, phone = 0, agentId = null, seq = null, eventAt = null }) =>
    db.prepare(`INSERT INTO notifications (at, source, topic_ids, title, body, mac, phone, agent_id, seq, event_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING id`)
      .get(iso(), source, JSON.stringify(topicIds.map(Number)), String(title), String(body), mac, phone,
        agentId == null ? null : Number(agentId), seq == null ? null : Number(seq), eventAt).id;

  // Crew says it is running and notifying (POST /notifier-alive).
  const alive = () => db.prepare("INSERT INTO meta (k, v) VALUES ('notifier.alive_at', ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(iso());
  const crewAlive = () => {
    const v = db.prepare("SELECT v FROM meta WHERE k = 'notifier.alive_at'").get()?.v;
    return Boolean(v) && now() - Date.parse(v) < ALIVE_MS;
  };

  // The poller's and the reminders' way: shown by macOS only when Crew is not there to say it; logged either way.
  const fallback = async (source, { topicIds = [], title, body = "", eventAt = null }, show = osascript) => {
    const row = { source, topicIds, title, body, eventAt };
    if (crewAlive()) return log({ ...row, mac: "crew" });
    try { await show(title, body); return log({ ...row, mac: "osascript" }); }
    catch (e) { return log({ ...row, mac: `failed: ${e.message}`.slice(0, 200) }); }
  };

  const rows = (r) => r.map((n) => ({ ...n, topic_ids: JSON.parse(n.topic_ids) }));
  const recent = (limit = 50) => rows(db.prepare("SELECT * FROM notifications ORDER BY id DESC LIMIT ?").all(Math.min(500, Number(limit) || 50)));
  // A ticket's (every one naming it, grouped ones too) and an agent's, oldest first.
  const forTopic = (id) => rows(db.prepare(`SELECT * FROM notifications WHERE EXISTS (SELECT 1 FROM json_each(topic_ids) WHERE value = ?)
    ORDER BY id LIMIT 500`).all(Number(id)));
  const forAgent = (id) => rows(db.prepare("SELECT * FROM notifications WHERE agent_id = ? ORDER BY id LIMIT 500").all(Number(id)));

  return { log, alive, crewAlive, fallback, recent, forTopic, forAgent };
};
