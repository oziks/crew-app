import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDb } from "../notion.mjs";
import { rereview, createPrWatch, feedbackOf, linkPr, parse, prEvent, prUrl, unlinkPr } from "./prs.mjs";

test("gh's answer becomes state, checks and review", () => {
  assert.deepEqual(parse({ state: "OPEN", isDraft: false, reviewDecision: "CHANGES_REQUESTED",
    statusCheckRollup: [{ conclusion: "SUCCESS" }, { conclusion: "FAILURE" }] }), { title: null, state: "open", draft: 0, checks: "fail", review: "changes", head: null, feedback: null });
  assert.equal(parse({ state: "OPEN", statusCheckRollup: [{ conclusion: "SUCCESS" }, { status: "IN_PROGRESS", conclusion: "" }] }).checks, "pending");
  assert.equal(parse({ state: "MERGED", statusCheckRollup: [{ conclusion: "SUCCESS" }, { conclusion: "SKIPPED" }] }).checks, "pass");
  assert.equal(parse({ state: "OPEN", statusCheckRollup: [] }).checks, null);
});

test("a pass reads open tickets' PRs and leaves finished ones alone", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "prs-")), "inbox.db"));
  const topic = (state) => db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p' || (SELECT count(*) FROM topics), 't', 'u', 'assigned', '', ?, 'x', 'x') RETURNING id`).get(state).id;
  const add = (url, t, state) => db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES (?, 1, ?, 'x', ?)").run(url, t, state);
  add("open-ticket", topic("doing"), null);
  add("done-merged", topic("done"), "merged");
  const read = [];
  await createPrWatch({ db, read: async (url) => { read.push(url); return { state: "OPEN", isDraft: true }; }, now: () => "T" }).tick();
  assert.deepEqual(read, ["open-ticket"]);
  assert.deepEqual({ ...db.prepare("SELECT state, draft, checked_at FROM prs WHERE url = 'open-ticket'").get() }, { state: "open", draft: 1, checked_at: "T" });
});

test("a PR seen open then merged is told once; one first read already merged is not", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "prs-")), "inbox.db"));
  const t = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p', 't', 'u', 'assigned', '', 'doing', 'x', 'x') RETURNING id`).get().id;
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'open'), ('b', 13, ?, 'x', NULL)").run(t, t);
  const merged = [];
  const watch = createPrWatch({ db, read: async () => ({ state: "MERGED" }), onMerged: (pr) => merged.push(pr) });
  await watch.tick();
  await watch.tick();
  assert.deepEqual(merged, [{ topic_id: t, url: "a", number: 12 }]);
});

test("a PR linked by hand: number or URL, once, to an existing topic, and unlinked", () => {
  process.env.CREW_GITHUB_REPO = "acme/app";
  const db = openDb(join(mkdtempSync(join(tmpdir(), "prs-")), "inbox.db"));
  const topic = () => db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p' || (SELECT count(*) FROM topics), 't', 'u', 'assigned', '', 'triaged', 'x', 'x') RETURNING id`).get().id;
  const [a, b] = [topic(), topic()];
  assert.equal(prUrl("https://github.com/acme/app/pull/23800/files"), "https://github.com/acme/app/pull/23800");
  assert.throws(() => prUrl("https://github.com/acme/app/issues/1"), /not a PR/);
  assert.deepEqual(linkPr(db, a, "23800", "T"), { url: "https://github.com/acme/app/pull/23800", added: true, topic_id: a });
  assert.equal(linkPr(db, b, "https://github.com/acme/app/pull/23800").topic_id, a);
  assert.throws(() => linkPr(db, 999, "1"), /topic 999 not found/);
  assert.deepEqual({ ...db.prepare("SELECT number, agent_id, created_at FROM prs").get() }, { number: 23800, agent_id: null, created_at: "T" });
  assert.equal(unlinkPr(db, b, "23800").removed, false);
  assert.equal(unlinkPr(db, a, "23800").removed, true);
});

test("an open PR with failed checks is told at each pass with its head commit", async () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "prs-")), "inbox.db"));
  const t = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p', 't', 'u', 'assigned', '', 'doing', 'x', 'x') RETURNING id`).get().id;
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('a', 12, ?, 'x', 'open'), ('b', 13, ?, 'x', 'open')").run(t, t);
  const red = [];
  const gh = { a: { state: "OPEN", headRefOid: "sha-a", statusCheckRollup: [{ conclusion: "FAILURE" }] }, b: { state: "OPEN", headRefOid: "sha-b", statusCheckRollup: [{ conclusion: "SUCCESS" }] } };
  await createPrWatch({ db, read: async (url) => gh[url], onRed: (pr) => red.push(pr) }).tick();
  assert.deepEqual(red, [{ topic_id: t, url: "a", number: 12, sha: "sha-a" }]);
  assert.equal(db.prepare("SELECT head FROM prs WHERE url = 'a'").get().head, "sha-a");
});

const watched = () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "prs-")), "inbox.db"));
  const t = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p', 't', 'u', 'assigned', '', 'doing', 'x', 'x') RETURNING id`).get().id;
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at) VALUES ('a', 12, ?, 'x')").run(t);
  return { db, t };
};
const run = (checks, head) => ({ state: "OPEN", headRefOid: head, statusCheckRollup: [{ conclusion: checks === "pass" ? "SUCCESS" : checks === "fail" ? "FAILURE" : "" }] });

test("a green CI is told once per commit, when it was pending, red or on another commit at the last read", async () => {
  const { db, t } = watched();
  const green = [];
  let gh = run("pending", "s1");
  const watch = createPrWatch({ db, read: async () => gh, onGreen: (pr) => green.push(pr) });
  await watch.tick(); // pending
  gh = run("pass", "s1");
  await watch.tick(); // green: told
  await watch.tick(); // still green on s1: not again
  gh = run("pass", "s2");
  await watch.tick(); // a new commit, green at once: told
  gh = run("fail", "s3");
  await watch.tick();
  assert.deepEqual(green, [{ topic_id: t, url: "a", number: 12, sha: "s1" }, { topic_id: t, url: "a", number: 12, sha: "s2" }]);
});

test("someone else's newest review or comment; the PR author's own are not feedback", () => {
  assert.equal(feedbackOf({ author: { login: "alex" }, comments: [{ author: { login: "alex" }, createdAt: "2026-12-19T10:00:00Z", body: "pushed" }] }), null);
  assert.deepEqual(feedbackOf({ author: { login: "alex" },
    reviews: [{ author: { login: "review-bot" }, submittedAt: "2026-12-19T10:05:00Z", state: "CHANGES_REQUESTED", body: "Missing   a test\nfor x" }],
    comments: [{ author: { login: "lea" }, createdAt: "2026-12-19T10:01:00Z", body: "nice" }] }),
    { at: "2026-12-19T10:05:00Z", by: "review-bot", kind: "review", state: "CHANGES_REQUESTED", text: "Missing a test for x" });
});

test("a new review wakes once; the reviews already there at the first read do not", async () => {
  const { db, t } = watched();
  const told = [];
  const review = (at) => ({ author: { login: "review-bot" }, submittedAt: at, state: "COMMENTED", body: "nit" });
  let gh = { ...run("pass", "s1"), author: { login: "alex" }, reviews: [review("2026-12-19T09:00:00Z")] };
  const watch = createPrWatch({ db, read: async () => gh, onFeedback: (pr) => told.push(pr) });
  await watch.tick(); // first read: the old review only sets the mark
  await watch.tick();
  gh = { ...gh, reviews: [review("2026-12-19T09:00:00Z"), review("2026-12-19T10:00:00Z")] };
  await watch.tick();
  await watch.tick();
  assert.deepEqual(told.map((f) => [f.number, f.at, f.by]), [[12, "2026-12-19T10:00:00Z", "review-bot"]]);
  assert.equal(db.prepare("SELECT feedback_at FROM prs").get().feedback_at, "2026-12-19T10:00:00Z");
});

test("a PR read with no feedback yet: its first review wakes", async () => {
  const { db } = watched();
  const told = [];
  let gh = { ...run("pass", "s1"), author: { login: "alex" } };
  const watch = createPrWatch({ db, read: async () => gh, onFeedback: (pr) => told.push(pr) });
  await watch.tick();
  gh = { ...gh, comments: [{ author: { login: "lea" }, createdAt: "2026-12-19T11:00:00Z", body: "why?" }] };
  await watch.tick();
  assert.equal(told.length, 1);
});

test("the minute pass reads only the PRs an agent waits on: checks running, or pushed to since the last read", async () => {
  const { db, t } = watched();
  db.prepare("UPDATE prs SET state = 'open', checks = 'pass', checked_at = '2026-12-19T10:00:00.000Z'").run();
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state, checks, checked_at) VALUES ('b', 13, ?, 'y', 'open', 'pending', '2026-12-19T10:00:00.000Z')").run(t);
  const read = [];
  const watch = createPrWatch({ db, read: async (url) => { read.push(url); return run("pending", "s"); }, now: () => "2026-12-19T10:01:00.000Z" });
  await watch.tick({ hot: true });
  assert.deepEqual(read, [], "no live agent on the ticket: nothing hot");
  const agent = db.prepare(`INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at) VALUES (?, 'fix', 's', 'engine', '/w', 'input', 'x') RETURNING id`).get(t).id;
  await watch.tick({ hot: true });
  assert.deepEqual(read, ["b"], "only the PR whose checks run");
  db.prepare("INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (?, 1, 'tool', ?, '2026-12-19T10:02:00.000Z')")
    .run(agent, JSON.stringify({ name: "Bash", input: { command: "git push origin fix/x" } }));
  read.length = 0;
  await watch.tick({ hot: true });
  assert.deepEqual(read.sort(), ["a", "b"], "a push since the last read makes a green PR hot again");
  db.prepare("UPDATE agents SET status = 'ended'").run();
  read.length = 0;
  await watch.tick({ hot: true });
  assert.deepEqual(read, [], "an ended agent waits on nothing");
});

test("which tool calls open a PR, and the PR their result names", async () => {
  const { createsPr, prInResult } = await import("./prs.mjs");
  assert.equal(createsPr("Bash", { command: "cd x && gh pr create --fill" }), true);
  assert.equal(createsPr("Bash", { command: "gh pr view 1; ghpr create" }), false);
  assert.equal(createsPr("Bash", { command: "echo 'gh pr created'" }), false);
  assert.equal(createsPr("mcp__github__create_pull_request", {}), true);
  assert.equal(createsPr("Read", { command: "gh pr create" }), false);
  assert.equal(prInResult("remote: https://github.com/o/r/pull/new/fix/x\nhttps://github.com/o/r/pull/12"), "https://github.com/o/r/pull/12");
  assert.equal(prInResult("no url"), null);
});

test("a new commit on an open, ready PR asks its reviewer again, once per commit; a draft or the first read does not", async () => {
  const { db, t } = watched();
  const pushed = [];
  let gh = run("pending", "s1");
  const watch = createPrWatch({ db, read: async () => gh, onPushed: (pr) => pushed.push(pr) });
  await watch.tick(); // first read: nothing to compare
  await watch.tick(); // same commit
  gh = run("pending", "s2");
  await watch.tick(); // new commit: told
  await watch.tick();
  gh = { ...run("pending", "s3"), isDraft: true };
  await watch.tick(); // a draft: not asked
  assert.deepEqual(pushed, [{ topic_id: t, url: "a", number: 12, sha: "s2" }]);
});

test("rereview asks GitHub for the set login on the PR's repo; empty login: nothing", async () => {
  const calls = [];
  const fake = (cmd, args, opts, cb) => { calls.push([cmd, ...args]); cb(null); };
  assert.equal(await rereview({ url: "https://github.com/acme/app/pull/24471" }, "review-bot", fake), true);
  assert.equal(await rereview({ url: "https://github.com/acme/app/pull/1" }, "", fake), false);
  assert.deepEqual(calls, [["gh", "api", "-X", "POST", "repos/acme/app/pulls/24471/requested_reviewers", "-f", "reviewers[]=review-bot"]]);
});

test("a PR's last change, the most telling first, for the inbox's Dernière action", () => {
  const open = { state: "open", draft: 0, checks: "pending", review: null, head: "a", feedback_at: "" };
  assert.equal(prEvent(null, { ...open }), null, "first read: nothing changed");
  assert.equal(prEvent(open, { ...open, state: "merged" }), "merged");
  assert.equal(prEvent({ ...open, draft: 1 }, { ...open, draft: 0 }), "ready");
  assert.equal(prEvent(open, { ...open, checks: "fail" }), "ci_red");
  assert.equal(prEvent(open, { ...open, checks: "pass" }), "ci_green");
  assert.equal(prEvent(open, { ...open, review: "approved", checks: "fail" }), "approved", "a verdict reads before the CI");
  assert.equal(prEvent(open, { ...open, feedback: { at: "2026-12-23T10:00:00Z", by: "vince" } }), "feedback:vince");
  assert.equal(prEvent(open, { ...open }), null);
});
