// A finished ticket's disk, freed 30 days on (Réglages, cleanup.days; 0: never): its worktree (ticket-<id>, the only kind Crew makes) and its agents'
// screenshots and test browser leftovers (agent-<id>). Finished: done or ignored, no activity since (a state change, a
// Notion event, an agent's message), no agent at work. The ticket, its Notion snapshot (the poller must not replay it)
// and its agents' conversations stay. A worktree holding work (changed files, commits on no remote) is never removed:
// it is listed as skipped, for the user to look at. Runs at the engine's start and once a day; GET /cleanup lists, dry.
import { worktreesDir } from "../config.mjs";
import { execFile } from "node:child_process";
import { existsSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, relative } from "node:path";
import { promisify } from "node:util";
import { settings } from "./reminders.mjs";
import { worktreePath } from "./worktree.mjs";
import { ui } from "./texts.mjs";

const run = promisify(execFile);
const git = async (cwd, ...args) => (await run("git", ["-C", cwd, ...args], { maxBuffer: 4 << 20 })).stdout.trim();

export const TTL_DAYS = 30;

// The user's TTL from the settings (Réglages): 0 turns the cleanup off.
export const ttlDays = (db) => {
  const n = Number(settings(db)["cleanup.days"]);
  return Number.isInteger(n) && n >= 0 ? n : TTL_DAYS;
};

// The finished tickets past the TTL, each with its agents' ids.
export const due = (db, { now = Date.now(), days = TTL_DAYS } = {}) => {
  const before = new Date(now - days * 86_400_000).toISOString();
  return db.prepare(`SELECT t.id, (SELECT group_concat(a.id) FROM agents a WHERE a.topic_id = t.id) AS agents,
      EXISTS (SELECT 1 FROM prs p WHERE p.topic_id = t.id AND p.state = 'merged')
        AND NOT EXISTS (SELECT 1 FROM prs p WHERE p.topic_id = t.id AND coalesce(p.state, 'open') = 'open') AS merged
    FROM topics t
    WHERE t.state IN ('done', 'ignored')
      AND max(t.updated_at, coalesce(t.event_at, ''), coalesce((SELECT max(e.at) FROM agent_events e JOIN agents a ON a.id = e.agent_id
        WHERE a.topic_id = t.id), '')) < ?
      AND NOT EXISTS (SELECT 1 FROM agents a WHERE a.topic_id = t.id AND a.status IN ('working', 'preparing'))
    ORDER BY t.id`).all(before).map((r) => ({ id: r.id, merged: Boolean(r.merged), agents: r.agents ? String(r.agents).split(",").map(Number) : [] }));
};

// Why a worktree must stay: its changed files, or commits HEAD has that no remote branch has. Null: nothing to lose.
// merged: the ticket's PRs are all closed and one merged; its squashed branch, deleted on GitHub, holds nothing more.
export const held = async (dir, { merged = false } = {}) => {
  if (await git(dir, "status", "--porcelain")) return ui("fichiers modifiés", "modified files");
  if (merged) return null;
  const ahead = Number(await git(dir, "rev-list", "--count", "HEAD", "--not", "--remotes"));
  const s = ahead > 1 ? "s" : "";
  return ahead ? ui(`${ahead} commit${s} non poussé${s}`, `${ahead} unpushed commit${s}`) : null;
};

// One pass. dry: only lists. worktrees: where ticket-<id> live; browser: where agent-<id> live.
export const cleanup = async (db, {
  now = Date.now(), days = ttlDays(db), dry = false,
  worktrees = worktreesDir(),
  browser = process.env.ENGINE_BROWSER_DIR ?? join(homedir(), ".notion-inbox", "browser"),
} = {}) => {
  const cleaned = [];
  const skipped = [];
  if (!days) return { dry, days, cleaned, skipped };
  for (const t of due(db, { now, days })) {
    const removed = [];
    const dir = worktreePath(t.id, worktrees);
    // Only <worktrees>/ticket-<id>: never another of the user's worktrees.
    if (basename(dir) === `ticket-${t.id}` && dirname(dir) === worktrees && existsSync(dir)) {
      try {
        const why = await held(dir, { merged: t.merged });
        if (why) { skipped.push({ topic_id: t.id, path: dir, reason: why }); continue; }
        if (!dry) {
          const repo = dirname(await git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir"));
          await git(repo, "worktree", "remove", "--force", dir);
        }
        removed.push(dir);
      } catch (e) {
        skipped.push({ topic_id: t.id, path: dir, reason: String(e.message ?? e).split("\n")[0] });
        continue;
      }
    }
    for (const id of t.agents) {
      const own = join(browser, `agent-${id}`);
      if (relative(browser, own) !== `agent-${id}` || !existsSync(own)) continue;
      if (!dry) rmSync(own, { recursive: true, force: true });
      removed.push(own);
    }
    if (removed.length) cleaned.push({ topic_id: t.id, removed });
  }
  return { dry, days, cleaned, skipped };
};
