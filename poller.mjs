// The notion-inbox daemon: polls Notion every POLL_MS into ~/.notion-inbox/inbox.db, prints one line per topic
// that needs the user and raises a macOS notification (NOTION_INBOX_NOTIFY=0 to mute). Run by start.sh.
import { claimPoller, releasePoller } from "./lock.mjs";
import { createNotion, loadEnv, openDb, watchedDbs } from "./notion.mjs";
import { createPoller } from "./poll.mjs";
import { createNotifications } from "./engine/notifications.mjs";
import { ui } from "./engine/texts.mjs";

loadEnv();
const USER_ID = process.env.NOTION_USER_ID;
const POLL_MS = Number(process.env.POLL_MS ?? 60_000);
if (!USER_ID) throw new Error("NOTION_USER_ID is required");

const db = openDb();
const instance = `${process.pid}`;

const alive = (pid) => {
  try {
    return process.kill(Number(pid), 0);
  } catch {
    return false;
  }
};
// A live poller (another start.sh, or a listener from before) keeps the lock: refuse instead of idling behind it.
const owner = db.prepare("SELECT json_extract(v, '$.id') AS id FROM meta WHERE k = 'poller'").get()?.id;
if (owner && owner !== instance && alive(owner)) {
  console.error(`A notion-inbox poller already runs (pid ${owner}).`);
  process.exit(1);
}
if (owner) releasePoller(db, owner); // dead owner: take over now rather than after the TTL

const clock = () => new Date().toTimeString().slice(0, 5);
const GLYPH = { assigned: "+", mention: "@", comment: "≡", status: "⇄", new_ticket: "*" };
// Shown by macOS only while Crew is not running to say it (engine/notifications.mjs); logged either way.
const notifications = createNotifications(db);

const poll = createPoller({
  db,
  notion: createNotion(),
  userId: USER_ID,
  watchedDbs: watchedDbs(),
  squad: process.env.NOTION_SQUAD,
  notify: ({ topicId, title, events, mine, at }) => {
    const glyphs = [...new Set(events.map((e) => GLYPH[e.kind] ?? "·"))].join("");
    console.log(`${clock()} ${glyphs} #${topicId} ${title}${mine ? "" : ui(" (pas à toi)", " (not yours)")}`);
    for (const e of events) console.log(`        ${e.detail.replaceAll("\n", " ").slice(0, 160)}`);
    if (process.env.NOTION_INBOX_NOTIFY !== "0") {
      notifications.fallback("poller", { topicIds: [topicId], title: `Notion inbox #${topicId}`, body: `${title}\n${events.at(-1).detail}`.slice(0, 200), eventAt: at }).catch(() => {});
    }
  },
});

process.on("exit", () => releasePoller(db, instance));
for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(signal, () => process.exit(0));

console.log(`${clock()} notion-inbox polls every ${POLL_MS / 1000}s (pid ${instance}). Ctrl+C to stop.`);
const loop = async () => {
  try {
    if (claimPoller(db, instance, Date.now(), 3 * POLL_MS)) await poll();
    else console.error(`${clock()} lock taken by another poller, skipping this tick`);
  } catch (e) {
    console.error(`${clock()} ${e.message}`);
  }
  setTimeout(loop, POLL_MS);
};
loop();
