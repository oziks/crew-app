// What an engine agent may do on its own. The user wants them autonomous: anything that stays on their machine and inside
// the ticket's worktree runs at once (reads, edits, tests, local git, sub-agents). Held for them: what leaves the machine
// or cannot be undone (push, PRs, Notion, Slack, POST requests, deletes and writes outside the worktree, sudo), plus the
// plans and questions they answer themselves.
import { isAbsolute, relative, resolve } from "node:path";
import { homedir } from "node:os";
import { userName } from "../config.mjs";
import { ui } from "./texts.mjs";

// The user, as the prompts name them (config "name").
const NAME = userName({ fallback: "the user" });

const ANSWERED = new Set(["ExitPlanMode", "AskUserQuestion"]);
const EDITS = new Set(["Write", "Edit", "MultiEdit", "NotebookEdit"]);

// Commands that publish, delete or escalate. Matched on each part of a chained command (&&, ||, ;, |).
export const OUTWARD = [
  /^git\s+push\b/,
  /^git\s+.*\bremote\s+(add|set-url)\b/,
  /^gh\s+(pr|issue|release|repo|gist|workflow|run)\s+(create|merge|close|reopen|comment|review|edit|delete|ready|rerun|cancel|fork|archive)\b/,
  /^gh\s+api\b.*(\s-X\s*(POST|PUT|PATCH|DELETE)|\s--method\s+(POST|PUT|PATCH|DELETE)|\s-f\s|\s-F\s|--field|--raw-field|--input)/i,
  /^curl\b.*(\s-X\s*(POST|PUT|PATCH|DELETE)|\s(-d|--data|--data-raw|--data-binary|-F|--form)\b)/i,
  /^(sudo|su|doas)\b/,
  /^(npm|pnpm|yarn)\s+(publish|unpublish|deprecate)\b/,
  /^docker\s+(push|login)\b/,
  /^(kubectl|helm|terraform|ssh|scp|rsync)\b/,
  /^(launchctl|osascript|shutdown|reboot)\b/,
];

// Notion, Slack and other services: reading is free, writing is held.
const MCP_WRITE = /(create|update|delete|move|comment|send|post|schedule|add|remove|set|resolve|upload|restore|duplicate|stop|spawn|complete|confirm|draft)/i;

export const parts = (command) => command.split(/&&|\|\||;|\||\n/).map((p) => p.trim().replace(/^(env\s+)?(\w+=\S+\s+)*/, "")).filter(Boolean);

const inside = (path, cwd) => {
  if (!path || !cwd) return false;
  const abs = resolve(cwd, path.replace(/^~(?=\/|$)/, homedir()));
  const rel = relative(resolve(cwd), abs);
  return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
};
const scratch = (path) => /^\/(private\/)?tmp\//.test(path ?? "") || /^\/private\/var\/folders\//.test(path ?? "");

// rm with a target outside the worktree (or a wildcard root such as / or ~).
export const wideDelete = (part, cwd) => {
  const m = part.match(/^rm\s+(.*)$/);
  if (!m) return false;
  const targets = m[1].split(/\s+/).filter((a) => a && !a.startsWith("-"));
  return targets.some((t) => !inside(t, cwd) && !scratch(t));
};

// The agent's own test browser (browser.mjs) may open and drive local dev and test pages on its own: the local stack,
// a dev server, *.localhost and *.test hosts. Another site asks the user, and once there nothing types or runs in it
// without them. Uploads and raw Playwright code always ask.
export const localUrl = (url) => {
  if (/^about:blank$/i.test(String(url ?? "").trim())) return true;
  let u;
  try { u = new URL(String(url ?? "")); } catch { return false; }
  if (!["http:", "https:"].includes(u.protocol)) return false;
  const h = u.hostname.toLowerCase().replace(/^\[|\]$/g, "");
  return h === "localhost" || h === "127.0.0.1" || h === "::1" || h.endsWith(".localhost") || h.endsWith(".test");
};
const BROWSER_READ = new Set(["snapshot", "take_screenshot", "console_messages", "network_requests", "network_request", "find",
  "get_config", "cookie_get", "cookie_list", "localstorage_get", "localstorage_list", "route_list", "wait_for", "resize",
  "close", "navigate_back", "emulate_media"]);
const BROWSER_HELD = new Set(["file_upload", "drop", "run_code_unsafe"]);
// The host of a URL, lower case, or null.
export const hostOf = (url) => {
  try {
    const u = new URL(String(url ?? ""));
    return ["http:", "https:"].includes(u.protocol) ? u.hostname.toLowerCase() : null;
  } catch { return null; }
};
// A password typed by the agent: the element's description, or a form field's name or type, says so.
const PASSWORD = /pass(word|wd|code)?\b|mot de passe|\bmdp\b|\bpin\b|otp|2fa|secret/i;
export const typesPassword = (action, input = {}) => {
  if (action === "type") return PASSWORD.test(`${input.element ?? ""} ${input.ref ?? ""}`);
  if (action === "fill_form") return (input.fields ?? []).some((f) => f?.type === "password" || PASSWORD.test(`${f?.name ?? ""}`));
  return false;
};
// page: the URL the agent's browser is on (null before its first page).
// sites: { autonomous: Set of hosts it may act on (the user's "toujours" plus this agent's "cette fois"), logged: Set of
// hosts with a saved session }. Exact host match: a subdomain is another site.
export const browserDecide = (action, input = {}, page = null, sites = {}) => {
  const autonomous = sites.autonomous ?? new Set();
  const logged = sites.logged ?? new Set();
  if (action === "navigate" || (action === "tabs" && input.url)) {
    if (localUrl(input.url)) return { ask: false };
    const host = hostOf(input.url);
    return host && (autonomous.has(host) || logged.has(host)) ? { ask: false } : { ask: true, reason: ui("ouvre un site hors de ta stack locale", "opens a site outside your local stack") };
  }
  if (BROWSER_HELD.has(action)) return { ask: true, reason: ui("envoie un fichier ou du code dans la page", "sends a file or code into the page") };
  if (BROWSER_READ.has(action) || page == null || localUrl(page)) return { ask: false };
  // The user logs in themselves: never a password typed by an agent on a real site.
  if (typesPassword(action, input)) return { ask: true, deny: true, reason: `Never type a password on a real site: propose login, ${NAME} logs in on their own in a separate window.` };
  if (autonomous.has(hostOf(page))) return { ask: false };
  return { ask: true, reason: ui("agit sur un site hors de ta stack locale", "acts on a site outside your local stack") };
};

// "allow" or "ask": the reason says why it is held, for the permission card.
// page: where the agent's test browser is, for its browser tools.
// sites: what the user let its browser do on other hosts (browserDecide).
export const decide = (tool, input = {}, { cwd, page = null, sites = {} } = {}) => {
  if (ANSWERED.has(tool)) return { ask: true, reason: ui("à toi de répondre", "yours to answer") };
  if (EDITS.has(tool)) {
    const path = input.file_path ?? input.notebook_path;
    return inside(path, cwd) || scratch(path) ? { ask: false } : { ask: true, reason: ui("écrit hors du worktree", "writes outside the worktree") };
  }
  if (tool === "Bash") {
    for (const part of parts(input.command ?? "")) {
      if (OUTWARD.some((r) => r.test(part))) return { ask: true, reason: ui("sort de ta machine ou ne se défait pas", "leaves your machine or cannot be undone") };
      if (wideDelete(part, cwd)) return { ask: true, reason: ui("supprime hors du worktree", "deletes outside the worktree") };
    }
    return { ask: false };
  }
  if (tool.startsWith("mcp__pilot__")) return { ask: false }; // the engine's own tools for a pilot: they hold their children's calls
  if (tool.startsWith("mcp__assistant__")) return { ask: false };
  if (tool === "mcp__crew__propose") return { ask: false }; // a ticket agent's card: nothing changes before the user applies it // the assistant's: reads, and cards the user applies themselves
  if (tool.startsWith("mcp__browser__browser_")) return browserDecide(tool.slice("mcp__browser__browser_".length), input, page, sites);
  // Claude in Chrome drives the user's own Chrome, logged into their real accounts: every call waits for their yes. Agents test
  // in their own browser (mcp__browser__*).
  if (tool.startsWith("mcp__claude-in-chrome__")) return { ask: true, reason: ui("ton Chrome, avec tes vraies sessions : ton agent a son navigateur de test", "your Chrome, with your real sessions: your agent has its own test browser") };
  if (tool.startsWith("mcp__")) {
    const action = tool.split("__").slice(2).join("__");
    return MCP_WRITE.test(action) ? { ask: true, reason: ui("écrit dans un service externe", "writes to an external service") } : { ask: false };
  }
  return { ask: false };
};

// A ticket's Notion status written by an agent: Crew moves it (at launch) or proposes it to the user in a card (PR opened,
// all merged), never the agent, whatever a command or a settings allow rule tells it. Checked in a hook, so an allow
// rule cannot skip it.
export const statusWrite = (tool, input = {}) => {
  if (!/notion.*update.?page/i.test(tool)) return false;
  const props = input.properties ?? input.data?.properties ?? input.data ?? {};
  return typeof props === "object" && Object.keys(props).some((k) => /status|statut|lifecycle/i.test(k));
};
export const STATUS_WRITE_DENIED = `The ticket's Notion status is Crew's to manage: it moves it to in progress at launch and proposes the review and the deploy to ${NAME} as cards. Do not write it yourself; your other fields (RCA, Owners, linked PRs) stay allowed, without that status.`;
