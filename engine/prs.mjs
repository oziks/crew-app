// PR status, read from GitHub with the user's gh (read only): state, draft, checks, review, for the PRs of open tickets
// and the ones not merged or closed yet. A PR watch loop adds live events on top (ticket-action.sh pr-event).
import { execFile } from "node:child_process";

// author, reviews, comments: what someone else said on the PR, read in the same call (no extra request).
const FIELDS = "title,state,isDraft,reviewDecision,statusCheckRollup,headRefOid,author,reviews,comments";

// The newest review or comment left by someone other than the PR's author (the user and their agents write as them): its
// time, who, what kind, the review's verdict, the first lines of its text. null: none.
export const feedbackOf = (j) => {
  const me = j.author?.login ?? null;
  const items = [
    ...(j.reviews ?? []).map((r) => ({ at: r.submittedAt, by: r.author?.login, kind: "review", state: r.state ?? null, text: r.body })),
    ...(j.comments ?? []).map((c) => ({ at: c.createdAt, by: c.author?.login, kind: "comment", state: null, text: c.body })),
  ].filter((i) => i.at && i.by && i.by !== me);
  const last = items.sort((a, b) => String(a.at).localeCompare(String(b.at))).at(-1);
  return last ? { ...last, text: String(last.text ?? "").replace(/\s+/g, " ").trim().slice(0, 400) } : null;
};

// gh's JSON → what the inbox keeps. checks: fail when one failed, pending while one runs, pass when all are done.
export const parse = (j) => {
  const runs = (j.statusCheckRollup ?? []).map((c) => c.conclusion || c.state || "");
  const failed = runs.some((r) => ["FAILURE", "CANCELLED", "TIMED_OUT", "ERROR", "ACTION_REQUIRED"].includes(r));
  const pending = runs.some((r) => ["", "PENDING", "QUEUED", "IN_PROGRESS", "EXPECTED", "WAITING"].includes(r));
  return {
    title: j.title ?? null,
    state: String(j.state ?? "").toLowerCase() || null, // open | merged | closed
    draft: j.isDraft ? 1 : 0,
    checks: runs.length === 0 ? null : failed ? "fail" : pending ? "pending" : "pass",
    review: ({ APPROVED: "approved", CHANGES_REQUESTED: "changes", REVIEW_REQUIRED: "required" })[j.reviewDecision] ?? null,
    head: j.headRefOid ?? null, // the commit the checks ran on
    feedback: feedbackOf(j),
  };
};

// ref: a PR URL, or a bare number for the configured GitHub repository (config "github.repo": "owner/name").
export const prUrl = (ref) => {
  const s = String(ref ?? "").trim();
  if (/^\d+$/.test(s)) {
    const repo = process.env.CREW_GITHUB_REPO;
    if (!repo) throw new Error(`a bare PR number needs "github.repo" in the config: ${s}`);
    return `https://github.com/${repo}/pull/${s}`;
  }
  const m = s.match(/^https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+/);
  if (!m) throw new Error(`not a PR URL or number: ${s}`);
  return m[0];
};

// A PR someone else opened, tied to a topic by hand (no agent); the watch fills its title and state on its next pass.
export const linkPr = (db, topicId, ref, now = new Date().toISOString()) => {
  const url = prUrl(ref);
  if (!db.prepare("SELECT 1 FROM topics WHERE id = ?").get(topicId)) throw new Error(`topic ${topicId} not found`);
  const added = db.prepare("INSERT OR IGNORE INTO prs (url, number, topic_id, created_at) VALUES (?, ?, ?, ?)")
    .run(url, Number(url.split("/").pop()), topicId, now).changes > 0;
  return { url, added, topic_id: db.prepare("SELECT topic_id FROM prs WHERE url = ?").get(url).topic_id };
};

// A tool call that opens a PR: `gh pr create` in a Bash command, or a create_pull_request tool (GitHub's MCP).
export const createsPr = (name, input) => name === "Bash"
  ? /(^|[^\w])gh\s+pr\s+create\b/.test(String(input?.command ?? ""))
  : /create_pull_request/.test(String(name ?? ""));

// The PR its result names: gh prints the new PR's URL, or the existing one's when the branch already has a PR. Not the
// push's « pull/new/<branch> » hint (no number there).
export const prInResult = (text) => String(text ?? "").match(/https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+/)?.[0] ?? null;

// A PR an agent opened itself, kept with the agent's ticket: the engine reads it from the tool's result. Never moves a PR already
// on a ticket; nothing for an agent without a ticket (the assistant, a pilot).
export const linkAgentPr = (db, agentId, url, now = new Date().toISOString()) => {
  const r = db.prepare(`INSERT OR IGNORE INTO prs (url, number, topic_id, agent_id, created_at)
    SELECT ?, ?, topic_id, id, ? FROM agents WHERE id = ? AND topic_id IS NOT NULL`).run(url, Number(url.split("/").pop()), now, agentId);
  return r.changes > 0;
};

export const unlinkPr = (db, topicId, ref) => {
  const url = prUrl(ref);
  return { url, removed: db.prepare("DELETE FROM prs WHERE url = ? AND topic_id = ?").run(url, topicId).changes > 0 };
};

// Asks `login` to review the PR again (Réglages › GitHub): a new commit is new code to read. Nothing when login is empty;
// a failure (no rights, offline) is left: the next commit asks again.
export const rereview = ({ url }, login, run = execFile) => new Promise((resolve) => {
  const m = String(url).match(/github\.com\/([\w.-]+)\/([\w.-]+)\/pull\/(\d+)/);
  if (!login || !m) return resolve(false);
  run("gh", ["api", "-X", "POST", `repos/${m[1]}/${m[2]}/pulls/${m[3]}/requested_reviewers`, "-f", `reviewers[]=${login}`],
    { timeout: 30_000 }, (err) => resolve(!err));
});

const gh = (url) => new Promise((resolve, reject) =>
  execFile("gh", ["pr", "view", url, "--json", FIELDS], { timeout: 30_000 }, (err, out) => (err ? reject(err) : resolve(JSON.parse(out)))));

// onMerged({ topic_id, url, number }): a PR seen open before and merged now (once per PR), told at the end of the pass,
// once every PR of it is read (the engine looks at all of a ticket's PRs).
// onOpened({ topic_id, url, number }): a PR open and ready now that was not before (new, reopened or out of draft).
// onRed({ topic_id, url, number, sha }): an open PR whose checks failed, at every pass (the engine tells once per sha).
// onGreen({ topic_id, url, number, sha }): an open PR whose checks just passed: they were pending, red, never read, or on
// another commit at the last pass (the engine tells once per sha).
// onFeedback({ topic_id, url, number, at, by, kind, state, text }): a review or comment from someone else, newer than the
// last one seen. Not on a PR's first read since the column exists (its old reviews are not news).
// onPushed({ topic_id, url, number, sha }): an open, ready PR on a new commit since the last read (once per commit): the
// engine asks its reviewer again (settings, github.rereview), as a PR watch loop would after each push.
// Agents no longer watch their CI themselves: these wake them (engine ciRed, ciGreen, prFeedback).
// What changed on a PR between two reads, the most telling first; null: nothing worth a line. before null: first read.
export const prEvent = (before, s) => {
  if (!before) return null;
  if (s.state !== before.state && ["merged", "closed"].includes(s.state)) return s.state;
  if (s.state === "open" && before.state === "open" && before.draft && !s.draft) return "ready";
  if (s.state === "open" && before.state !== "open" && before.state != null) return "opened";
  if (s.review !== before.review && ["approved", "changes"].includes(s.review)) return s.review;
  if (s.feedback && before.feedback_at != null && s.feedback.at > before.feedback_at) return `feedback:${s.feedback.by}`;
  if (s.checks !== before.checks || (s.head && s.head !== before.head && s.checks !== "pending")) {
    if (s.checks === "fail") return "ci_red";
    if (s.checks === "pass" && before.checks !== "pass") return "ci_green";
  }
  return null;
};

export const createPrWatch = ({ db, read = gh, now = () => new Date().toISOString(), onMerged = () => {}, onOpened = () => {}, onRed = () => {}, onGreen = () => {}, onFeedback = () => {}, onPushed = () => {} }) => {
  const due = () => db.prepare(`SELECT p.url FROM prs p JOIN topics t ON t.id = p.topic_id
    WHERE p.state IS NULL OR p.state = 'open' OR t.state NOT IN ('done', 'ignored') ORDER BY p.created_at DESC LIMIT 30`).all();
  // The PRs an agent waits on: open (or never read), on a ticket with a live fix or chat agent, and either still running
  // their checks or pushed to by that agent since the last read. Read every minute, so a wake comes soon after the CI.
  const hot = () => db.prepare(`SELECT p.url FROM prs p WHERE (p.state IS NULL OR p.state = 'open')
    AND EXISTS (SELECT 1 FROM agents a WHERE a.topic_id = p.topic_id AND a.host = 'engine' AND a.kind IN ('fix', 'chat')
      AND a.status NOT IN ('ended', 'preparing') AND (p.checked_at IS NULL OR p.checks IS NULL OR p.checks = 'pending'
        OR EXISTS (SELECT 1 FROM agent_events e WHERE e.agent_id = a.id AND e.type = 'tool' AND e.at > p.checked_at
          AND json_extract(e.data, '$.name') = 'Bash' AND json_extract(e.data, '$.input.command') LIKE '%git push%')))
    ORDER BY p.created_at DESC LIMIT 10`).all();
  const save = db.prepare("UPDATE prs SET title = ?, state = ?, draft = ?, checks = ?, review = ?, head = ?, feedback_at = ?, checked_at = ? WHERE url = ?");
  let busy = false;
  // One pass, one PR at a time (gentle on GitHub's limits); a PR that fails to read keeps its last status. hot: only the
  // PRs an agent waits on. A pass still running when the next is due is not doubled.
  const tick = async ({ hot: hotOnly = false } = {}) => {
    if (busy) return;
    busy = true;
    try { await pass(hotOnly ? hot() : due()); } finally { busy = false; }
  };
  const pass = async (urls) => {
    const merged = [];
    for (const { url } of urls) {
      try {
        const s = parse(await read(url));
        const before = db.prepare("SELECT state, draft, topic_id, number, checks, review, head, checked_at, feedback_at FROM prs WHERE url = ?").get(url);
        save.run(s.title, s.state, s.draft, s.checks, s.review, s.head, s.feedback?.at ?? "", now(), url);
        const event = prEvent(before?.checked_at ? before : null, s);
        if (event) db.prepare("UPDATE prs SET event = ?, event_at = ? WHERE url = ?").run(event, event.startsWith("feedback:") ? s.feedback.at : now(), url);
        if (s.state === "merged" && before?.state && before.state !== "merged") {
          merged.push({ topic_id: before.topic_id, url, number: before.number });
        }
        if (before && s.state === "open" && !s.draft && !(before.state === "open" && !before.draft)) {
          onOpened({ topic_id: before.topic_id, url, number: before.number });
        }
        const pr = before && { topic_id: before.topic_id, url, number: before.number };
        if (s.state === "open" && s.checks === "fail" && s.head && before) onRed({ ...pr, sha: s.head });
        // Green now, and not already green on this commit at the last read.
        const wasGreen = before?.checks === "pass" && before.head === s.head;
        if (s.state === "open" && s.checks === "pass" && s.head && before && !wasGreen) onGreen({ ...pr, sha: s.head });
        if (s.state === "open" && !s.draft && s.head && before?.head && before.head !== s.head) onPushed({ ...pr, sha: s.head });
        // Feedback newer than the one stored at the last read; none stored yet (null): this read only sets the mark.
        if (s.state === "open" && s.feedback && before?.feedback_at != null && s.feedback.at > before.feedback_at) {
          onFeedback({ ...pr, ...s.feedback });
        }
      } catch { /* offline or no access: next pass */ }
    }
    for (const pr of merged) onMerged(pr);
  };
  return { tick, parse };
};
