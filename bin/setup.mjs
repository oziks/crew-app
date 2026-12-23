// Writes ~/.notion-inbox/config.json by asking, with the Notion integration's token (Keychain, service notion-inbox):
// who you are among the workspace's people, which databases to watch, your repository. Run by setup.sh; rerun it to
// change the answers (the current ones are the defaults). Nothing is sent anywhere but Notion's API.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname } from "node:path";
import { createInterface } from "node:readline/promises";
import { configPath } from "../config.mjs";
import { createNotion } from "../notion.mjs";

// Answers read line by line (not rl.question): piped answers then wait for their question instead of being dropped.
const rl = createInterface({ input: process.stdin, terminal: false });
const lines = rl[Symbol.asyncIterator]();
const ask = async (q, def = "") => {
  process.stdout.write(def ? `${q} [${def}] ` : `${q} `);
  const { value, done } = await lines.next();
  return (done ? "" : value).trim() || def;
};
const tilde = (p) => (p.startsWith(homedir()) ? `~${p.slice(homedir().length)}` : p);

const path = configPath();
const cfg = existsSync(path) ? JSON.parse(readFileSync(path, "utf8")) : {};
const notion = createNotion();

// Every page of a paginated Notion list.
const all = async (call) => {
  const out = [];
  let cursor;
  do {
    const r = await call(cursor);
    out.push(...r.results);
    cursor = r.has_more ? r.next_cursor : undefined;
  } while (cursor);
  return out;
};

console.log("\nCrew setup: a few questions, answers saved in " + tilde(path) + "\n");

cfg.name = await ask("Your first name (agents call you by it):", cfg.name ?? "");

// Two languages: the app's (default: the Mac's, French or English) and the one agents answer in.
const macLanguage = /^fr/i.test(Intl.DateTimeFormat().resolvedOptions().locale) ? "fr" : "en";
const lang = async (q, def) => {
  const v = (await ask(`${q} (en/fr):`, def)).toLowerCase();
  return ["en", "fr"].includes(v) ? v : def;
};
cfg.language = await lang("App language", cfg.language ?? macLanguage);
cfg.aiLanguage = await lang("Language agents answer in", cfg.aiLanguage ?? cfg.language);

// You, among the workspace's people (the integration needs "Read user information including email addresses").
const people = (await all((c) => notion(`users?page_size=100${c ? `&start_cursor=${c}` : ""}`))).filter((u) => u.type === "person");
const email = await ask("Your Notion email:", people.find((u) => u.id === cfg.notion?.userId)?.person?.email ?? "");
const me = people.find((u) => u.person?.email?.toLowerCase() === email.toLowerCase());
if (!me) {
  console.error(`No Notion member with ${email}. Check the email, and that the integration may read users' emails.`);
  process.exit(1);
}
console.log(`  → ${me.name}`);

// The databases to watch: the ones shared with the integration.
const dbs = await all((c) => notion("search", { filter: { property: "object", value: "database" }, page_size: 100, ...(c ? { start_cursor: c } : {}) }));
if (!dbs.length) {
  console.error("The integration sees no database: open each ticket database in Notion, ••• > Connections, add it.");
  process.exit(1);
}
const title = (d) => d.title.map((t) => t.plain_text).join("") || "(untitled)";
const watched = new Set((cfg.notion?.watchedDatabases ?? []).map((id) => id.replaceAll("-", "")));
dbs.forEach((d, i) => console.log(`  ${String(i + 1).padStart(2)}. ${title(d)}${watched.has(d.id.replaceAll("-", "")) ? "  (watched)" : ""}`));
const current = dbs.map((d, i) => (watched.has(d.id.replaceAll("-", "")) ? i + 1 : 0)).filter(Boolean).join(",");
const picked = (await ask("Databases to watch, by number (1,3):", current)).split(/[\s,]+/).map(Number).filter((n) => n >= 1 && n <= dbs.length);
if (!picked.length) {
  console.error("Pick at least one database.");
  process.exit(1);
}

const squad = await ask("Your team, as written in the databases' Squad property (empty: none):", cfg.notion?.squad ?? "");
cfg.notion = { userId: me.id, watchedDatabases: picked.map((n) => dbs[n - 1].id.replaceAll("-", "")), ...(squad ? { squad } : {}) };

const repo = await ask("The git repository agents work in:", cfg.repo ?? "");
if (repo) cfg.repo = tilde(repo.replace(/^~(?=\/)/, homedir()));
cfg.worktrees ??= "~/Projects/worktree";

rl.close();
mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
writeFileSync(path, JSON.stringify(cfg, null, 2) + "\n", { mode: 0o600 });
console.log(`\nSaved ${tilde(path)}. Edit it any time (keys: config.example.json).`);
