import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDb } from "../notion.mjs";
import { createNotifications } from "./notifications.mjs";

const setup = () => {
  let t = Date.parse("2026-12-22T10:00:00.000Z");
  const db = openDb(join(mkdtempSync(join(tmpdir(), "notif-")), "inbox.db"));
  return { db, n: createNotifications(db, { now: () => t }), later: (ms) => { t += ms; } };
};

test("while Crew is alive the poller and the reminders stay quiet, logged; without it they show", async () => {
  const { n, later } = setup();
  const shown = [];
  const show = async (title) => { shown.push(title); };
  await n.fallback("poller", { topicIds: [5], title: "Notion inbox #5", body: "x" }, show);
  assert.deepEqual(shown, ["Notion inbox #5"], "no Crew: macOS shows it");
  n.alive();
  await n.fallback("reminder", { topicIds: [6], title: "#6 · Rappel" }, show);
  assert.equal(shown.length, 1, "Crew says it");
  later(4 * 60_000);
  await n.fallback("reminder", { topicIds: [7], title: "#7 · Rappel" }, show);
  assert.equal(shown.length, 2, "Crew silent for 3 min: macOS again");
  assert.deepEqual(n.recent().map((r) => [r.source, r.topic_ids, r.mac]), [["reminder", [7], "osascript"], ["reminder", [6], "crew"], ["poller", [5], "osascript"]]);
});

test("a failed macOS notification is logged as failed, never lost silently", async () => {
  const { n } = setup();
  await n.fallback("poller", { title: "t" }, async () => { throw new Error("denied"); });
  assert.equal(n.recent()[0].mac, "failed: denied");
});

test("Crew's own: logged with what it showed and how many phones it went to", () => {
  const { n } = setup();
  n.log({ source: "crew", topicIds: [191, 49], title: "2 choses t'attendent", body: "#191\n#49", mac: "shown", phone: 1 });
  assert.deepEqual(n.recent(1).map((r) => [r.title, r.topic_ids, r.phone]), [["2 choses t'attendent", [191, 49], 1]]);
});

test("what set a notification off is kept, and read back per ticket and per agent", () => {
  const { n } = setup();
  n.log({ source: "crew", topicIds: [191], title: "#191", mac: "shown", agentId: 158, seq: 4200 });
  n.log({ source: "crew", topicIds: [191, 49], title: "2 choses", mac: "shown", eventAt: "2026-12-22T09:59:00.000Z" });
  n.log({ source: "crew", topicIds: [7], title: "#7", mac: "shown" });
  assert.deepEqual(n.forTopic(191).map((r) => [r.title, r.agent_id, r.seq]), [["#191", 158, 4200], ["2 choses", null, null]]);
  assert.deepEqual(n.forTopic(49).map((r) => r.event_at), ["2026-12-22T09:59:00.000Z"], "a grouped one belongs to each ticket it names");
  assert.deepEqual(n.forAgent(158).map((r) => r.title), ["#191"]);
});
