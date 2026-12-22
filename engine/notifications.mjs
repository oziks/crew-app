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

export const createNotifications = (db, { now = () => Date.now() } = {}) => {
  db.exec(SCHEMA);
  const iso = () => new Date(now()).toISOString();

  const log = ({ source, topicIds = [], title, body = "", mac, phone = 0 }) =>
    db.prepare("INSERT INTO notifications (at, source, topic_ids, title, body, mac, phone) VALUES (?, ?, ?, ?, ?, ?, ?) RETURNING id")
      .get(iso(), source, JSON.stringify(topicIds.map(Number)), String(title), String(body), mac, phone).id;

  // Crew says it is running and notifying (POST /notifier-alive).
  const alive = () => db.prepare("INSERT INTO meta (k, v) VALUES ('notifier.alive_at', ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(iso());
  const crewAlive = () => {
    const v = db.prepare("SELECT v FROM meta WHERE k = 'notifier.alive_at'").get()?.v;
    return Boolean(v) && now() - Date.parse(v) < ALIVE_MS;
  };

  // The poller's and the reminders' way: shown by macOS only when Crew is not there to say it; logged either way.
  const fallback = async (source, { topicIds = [], title, body = "" }, show = osascript) => {
    if (crewAlive()) return log({ source, topicIds, title, body, mac: "crew" });
    try { await show(title, body); return log({ source, topicIds, title, body, mac: "osascript" }); }
    catch (e) { return log({ source, topicIds, title, body, mac: `failed: ${e.message}`.slice(0, 200) }); }
  };

  const recent = (limit = 50) => db.prepare("SELECT * FROM notifications ORDER BY id DESC LIMIT ?").all(Math.min(500, Number(limit) || 50))
    .map((r) => ({ ...r, topic_ids: JSON.parse(r.topic_ids) }));

  return { log, alive, crewAlive, fallback, recent };
};
