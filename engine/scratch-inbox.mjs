// A scratch inbox for the apps' selftests: ticket #147 with an analyse agent (32) and a long free agent (33), a git
// repo for worktrees, and a second engine on it. Usage: node engine/scratch-inbox.mjs <dir> [--engine]
// Then: NOTION_INBOX_DB=<dir>/inbox.db ENGINE_CONFIG=<dir>/engine.json app/.build/debug/InboxIDE --selftest 147
import { execFileSync, spawn } from "node:child_process";
import { mkdirSync, openSync, rmSync } from "node:fs";
import { join } from "node:path";
import { openDb } from "../notion.mjs";

const dir = process.argv[2];
if (!dir) { console.error("usage: node engine/scratch-inbox.mjs <dir> [--engine]"); process.exit(2); }
rmSync(join(dir, "inbox.db"), { force: true });
mkdirSync(join(dir, "repo"), { recursive: true });
mkdirSync(join(dir, "wt"), { recursive: true });
try { execFileSync("git", ["-C", join(dir, "repo"), "rev-parse"], { stdio: "ignore" }); } catch {
  execFileSync("git", ["-C", join(dir, "repo"), "init", "-q", "-b", "main"]);
  execFileSync("git", ["-C", join(dir, "repo"), "commit", "-q", "--allow-empty", "-m", "init"]);
}

const db = openDb(join(dir, "inbox.db"));
const now = Date.now();
const iso = (minAgo) => new Date(now - minAgo * 60_000).toISOString();
db.prepare(`INSERT INTO topics (id, page_id, title, url, kinds, log, state, created_at, updated_at, event_at, seen_at, last_kind, notion_status)
  VALUES (147, 'test-page-147', 'add() soustrait au lieu d''additionner', 'https://www.notion.so/test-147', 'assigned,comment', ?, 'doing', ?, ?, ?, ?, 'comment', 'In progress')`)
  .run(`${iso(300)} assigned: Assigné à toi\n${iso(240)} status: Not started → In progress\n${iso(20)} comment: Léa : toujours cassé sur la prod, 2 + 2 donne 0`,
    iso(300), iso(20), iso(20), iso(60));
db.prepare(`INSERT INTO topics (id, page_id, title, url, kinds, log, state, created_at, updated_at, event_at, last_kind, notion_status)
  VALUES (148, 'test-page-148', 'Export CSV coupe les accents', 'https://www.notion.so/test-148', 'assigned', ?, 'new', ?, ?, ?, 'assigned', 'Not started')`)
  .run(`${iso(90)} assigned: Assigné à toi`, iso(90), iso(90), iso(90));

const agent = db.prepare(`INSERT INTO agents (id, topic_id, kind, session_id, started_at, status, status_at, host, cwd)
  VALUES (?, 147, ?, ?, ?, 'input', ?, 'engine', ?)`);
const event = db.prepare("INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (?, ?, ?, ?, ?)");
const cwd = join(dir, "wt", "ticket-147");
mkdirSync(cwd, { recursive: true }); // the agents' working directory: a resumed session starts there
agent.run(32, "analyse", "00000000-0000-4000-8000-000000000032", iso(200), iso(190), cwd);
agent.run(33, "chat", "00000000-0000-4000-8000-000000000033", iso(120), iso(5), cwd);
let seq = 0;
const add = (id, type, data, min) => event.run(id, ++seq, type, JSON.stringify(data), iso(min));
add(32, "user", { text: "Analyse le ticket" }, 200);
add(32, "text", { text: "La fonction `add` fait `a - b`. Il faut `a + b`, et un test qui le verrouille." }, 195);
add(32, "status", { status: "input" }, 190);
seq = 0;
// A long conversation, to see it open at its bottom at once.
for (let i = 0; i < 70; i++) {
  add(33, "user", { text: `Question ${i + 1} : et le cas ${i} ?` }, 120 - i);
  add(33, "text", { text: `Réponse ${i + 1}.\n\n- point un\n- point deux\n\n\`\`\`js\nexport const add = (a, b) => a + b; // ${i}\n\`\`\`\n\nDernière ligne de la réponse ${i + 1}.` }, 120 - i);
}
add(33, "status", { status: "input" }, 5);
db.close();
console.log(`test inbox in ${dir}: topics 147 148, agents 32 33`);

if (process.argv.includes("--engine")) {
  const log = openSync(join(dir, "engine.log"), "a");
  spawn(process.execPath, [new URL("./server.mjs", import.meta.url).pathname], {
    detached: true, stdio: ["ignore", log, log],
    env: { ...process.env, NOTION_INBOX_DB: join(dir, "inbox.db"), NOTION_INBOX_REPO: join(dir, "repo"),
      NOTION_INBOX_WORKTREES: join(dir, "wt"), ENGINE_PORT: process.env.ENGINE_PORT ?? "47899", ENGINE_CONFIG: join(dir, "engine.json") },
  }).unref();
  console.log("engine starting on", process.env.ENGINE_PORT ?? "47899");
}
