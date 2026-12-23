// Crew's own settings, one JSON file: ~/.notion-inbox/config.json (CREW_CONFIG points elsewhere). setup.sh writes it;
// config.example.json lists every key. An environment variable of the same meaning wins over the file, so tests and
// one-off runs set what they need without touching it.
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

export const configPath = () => process.env.CREW_CONFIG ?? join(homedir(), ".notion-inbox", "config.json");

const home = (p) => (typeof p === "string" && p.startsWith("~/") ? join(homedir(), p.slice(2)) : p);

// The file's keys, each with the environment variable the code reads.
const ENV = {
  name: "CREW_USER_NAME",
  "notion.userId": "NOTION_USER_ID",
  "notion.watchedDatabases": "NOTION_WATCHED_DBS",
  "notion.squad": "NOTION_SQUAD",
  repo: "NOTION_INBOX_REPO",
  branch: "NOTION_INBOX_BRANCH",
  worktrees: "NOTION_INBOX_WORKTREES",
  "github.repo": "CREW_GITHUB_REPO",
  devUrl: "CREW_DEV_URL",
};

export const readConfig = (path = configPath()) => {
  if (!existsSync(path)) return {};
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch (e) {
    throw new Error(`${path}: ${e.message}`);
  }
};

const pick = (obj, dotted) => dotted.split(".").reduce((o, k) => (o == null ? undefined : o[k]), obj);

// Copies the file's values into process.env, never over a variable already set.
export const applyConfig = (cfg = readConfig()) => {
  for (const [key, env] of Object.entries(ENV)) {
    const v = pick(cfg, key);
    if (v == null || v === "" || process.env[env] != null) continue;
    process.env[env] = Array.isArray(v) ? v.join(",") : String(home(v));
  }
  return cfg;
};

// One key's value: its environment variable, else the file's (read now, so it holds before applyConfig ran); undefined
// when neither is set.
export const configured = (key) => {
  const env = ENV[key] && process.env[ENV[key]];
  if (env) return env;
  const v = pick(readConfig(), key);
  return v == null || v === "" ? undefined : Array.isArray(v) ? v.join(",") : String(home(v));
};

// The user's own Claude Code command for a full fix ("commands": {"fix": "/ticket"}), else undefined: Crew then gives
// its fix agents a built-in instruction.
export const fixCommand = () => configured("commands.fix");

// capital: at the start of a sentence (the fallback is not a name); fallback: for English text ("the user").
export const userName = ({ capital = false, fallback = "l'utilisateur" } = {}) => {
  const name = configured("name")?.trim() || fallback;
  return capital ? name[0].toUpperCase() + name.slice(1) : name;
};

// The repository agents work in, and the branch their worktrees start from. Unset, conversations run from the home
// folder; a ticket's worktree needs it (required).
export const repoDir = ({ required = false } = {}) => {
  const r = process.env.NOTION_INBOX_REPO;
  if (r) return home(r);
  if (required) throw new Error(`No repository set: add "repo" to ${configPath()} (or NOTION_INBOX_REPO).`);
  return homedir();
};
export const baseBranch = () => process.env.NOTION_INBOX_BRANCH || "main";
export const worktreesDir = () => home(process.env.NOTION_INBOX_WORKTREES) || join(homedir(), "Projects", "worktree");

// The language agents answer in: "en" unless config "aiLanguage" (CREW_AI_LANGUAGE) is "fr". The prompts themselves
// are English; this only says which language to talk to the user in.
export const LANGUAGES = ["en", "fr"];
export const aiLanguage = () => {
  const v = (process.env.CREW_AI_LANGUAGE || configured("aiLanguage") || "en").toLowerCase();
  return LANGUAGES.includes(v) ? v : "en";
};

// The language of what Crew itself shows the user (errors, cards, notifications, journal lines), as the app's L10n:
// config "language" (CREW_LANGUAGE) when "fr" or "en", else the Mac's (French when its first language is French).
export const parseAppleLanguages = (out) => String(out ?? "").match(/[A-Za-z]{2,3}(?:[-_][\w-]+)?/)?.[0] ?? "";
let mac;
export const macLanguage = (read = () => execFileSync("defaults", ["read", "-g", "AppleLanguages"], { encoding: "utf8", timeout: 2000 })) => {
  if (mac === undefined) {
    try { mac = parseAppleLanguages(read()).toLowerCase().startsWith("fr") ? "fr" : "en"; } catch { mac = "en"; }
  }
  return mac;
};
export const resetMacLanguage = () => void (mac = undefined);
export const uiLanguage = ({ system = macLanguage } = {}) => {
  const v = (process.env.CREW_LANGUAGE || configured("language") || "").toLowerCase();
  return LANGUAGES.includes(v) ? v : system();
};

// The settings' starting values from the file ("settings": {"github.rereview": "…"}), over the built-in defaults.
export const settingDefaults = (cfg = readConfig()) => cfg.settings ?? {};
