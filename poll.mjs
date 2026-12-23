// One Notion poll: pages edited since the last poll, diffed against their snapshot, events stored as topics.
// Shared by the poller daemon (poller.mjs) and its tests; notify is told about each topic that needs the user.
import { detect, title } from "./detect.mjs";
import { freshComments, isMutedAuthor, personName, recordTopic, refreshParents, refreshPeople, syncTopicStatus } from "./notion.mjs";

export const createPoller = ({ db, notion, userId, watchedDbs = [], squad, notify = () => {}, now = () => new Date().toISOString() }) => {
  const getMeta = (k) => db.prepare("SELECT v FROM meta WHERE k = ?").get(k)?.v;
  const setMeta = (k, v) => db.prepare("INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(k, v);

  const recentPages = async (since) => {
    const pages = [];
    let cursor;
    do {
      const r = await notion("search", {
        filter: { property: "object", value: "page" },
        sort: { direction: "descending", timestamp: "last_edited_time" },
        page_size: 100,
        start_cursor: cursor,
      });
      for (const p of r.results) {
        if (p.last_edited_time < since) return pages;
        pages.push(p);
      }
      cursor = r.has_more ? r.next_cursor : undefined;
    } while (cursor && pages.length < 500);
    return pages;
  };

  const record = (page, events, mine) => {
    const at = now();
    // New tickets from an author the user muted (M in the pane): straight to ignored (h shows them), no notification.
    if (events.every((e) => e.kind === "new_ticket") && isMutedAuthor(db, page.created_by?.id)) {
      const muted = events.map((e) => ({ ...e, detail: `${e.detail} (auteur en sourdine)`, silent: true }));
      recordTopic(db, { page, title: title(page), url: page.url, events: muted, now: at, state: "ignored" });
      return;
    }
    const topicId = recordTopic(db, { page, title: title(page), url: page.url, events, now: at });
    if (!events.every((e) => e.silent)) notify({ topicId, title: title(page), url: page.url, events, mine, at });
  };

  return async () => {
    const startedAt = now();
    const last = getMeta("last_poll");
    const seeding = !last;
    const since = last ?? new Date(Date.parse(startedAt) - 24 * 3600_000).toISOString();
    // Notion batches last_edited_time: look 2 min further back, the snapshots dedupe.
    const pages = await recentPages(new Date(Date.parse(since) - 120_000).toISOString());
    for (const page of pages) {
      const row = db.prepare("SELECT snapshot FROM pages WHERE id = ?").get(page.id);
      const comments = freshComments(db, (await notion(`comments?block_id=${page.id}&page_size=100`)).results);
      const { events, snapshot, mine } = detect({
        page,
        prev: row ? JSON.parse(row.snapshot) : undefined,
        comments,
        userId,
        watchedDbs,
        since: last,
        squad,
      });
      db.prepare("INSERT INTO pages (id, snapshot) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET snapshot = excluded.snapshot").run(page.id, JSON.stringify(snapshot));
      if (events.length && !seeding) {
        for (const e of events) if (e.by) e.who = await personName(db, notion, e.by);
        record(page, events, mine);
      }
      syncTopicStatus(db, page.id, snapshot);
    }
    await refreshParents(db, notion, title);
    await refreshPeople(db, notion);
    setMeta("last_poll", startedAt);
  };
};
