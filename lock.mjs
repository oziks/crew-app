// One poller per inbox.db: guards against two pollers (start.sh run twice in a race, or by hand) sharing the SQLite file.
// Single statement, so the claim is atomic across processes sharing the SQLite file.
export const claimPoller = (db, id, now, ttlMs) =>
  db
    .prepare(
      `INSERT INTO meta (k, v) VALUES ('poller', json_object('id', ?1, 'at', ?2))
       ON CONFLICT(k) DO UPDATE SET v = excluded.v
       WHERE json_extract(meta.v, '$.id') = ?1 OR json_extract(meta.v, '$.at') < ?3`,
    )
    .run(id, now, now - ttlMs).changes > 0;

// On exit, so another server takes over at its next tick instead of waiting for the TTL (kept for crashes).
export const releasePoller = (db, id) =>
  db.prepare("DELETE FROM meta WHERE k = 'poller' AND json_extract(v, '$.id') = ?").run(id);
