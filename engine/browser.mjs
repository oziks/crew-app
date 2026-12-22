// A ticket agent's own test browser: Microsoft's Playwright MCP over stdio, one per agent. It runs the installed Google
// Chrome (no Chromium download) headless, isolated (its profile in memory, so agents never share a locked one), never
// the user's: their cookies and sessions stay out of reach. It starts with the sessions the user opened themselves on the sites
// they logged into (sites.mjs), merged into dir/agent-<id>/state.json. Screenshots, snapshots and console logs go to
// dir/<agent>/out, where the app reads the screenshots back. Which pages it may open and type into is policy.mjs's call (browserDecide).
import { chmodSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join, relative, isAbsolute, resolve } from "node:path";

export const SERVER = "browser"; // its tools are mcp__browser__browser_*

const cli = () => join(dirname(createRequire(import.meta.url).resolve("@playwright/mcp/package.json")), "cli.js");

// profile: where an agent's persistent profile lived before isolated browsers, removed with it if still there.
export const browserDirs = (dir, id) => ({ profile: join(dir, `agent-${id}`, "profile"), out: join(dir, `agent-${id}`, "out"),
  state: join(dir, `agent-${id}`, "state.json") });

// The stdio server config the Agent SDK expects. headed: the user watches it work (ENGINE_BROWSER_HEADED=1).
// state: the sessions to start with ({ cookies, origins }), written for this agent only (mode 600); none: a blank one.
export const browserConfig = (dir, id, { headed = false, state = null, command = process.execPath, script = cli() } = {}) => {
  const { out, state: file } = browserDirs(dir, id);
  mkdirSync(out, { recursive: true });
  const sessions = state && (state.cookies?.length || state.origins?.length);
  if (sessions) {
    writeFileSync(file, JSON.stringify(state), { mode: 0o600 });
    chmodSync(file, 0o600);
  } else rmSync(file, { force: true });
  return {
    type: "stdio",
    command,
    args: [script, "--browser", "chrome", ...(headed ? [] : ["--headless"]), "--isolated", ...(sessions ? ["--storage-state", file] : []),
      "--output-dir", out, "--file-paths", "absolute"],
  };
};

// An ended agent's sessions (its state file, an old profile) removed; its out dir stays, the transcript shows its
// screenshots. Only dir/agent-<integer>/{profile,state.json}, checked to lie under dir: nothing else is ever removed.
export const removeProfile = (dir, id) => {
  if (!dir || !Number.isInteger(Number(id)) || Number(id) <= 0) return false;
  const root = resolve(dir);
  const { profile, state } = browserDirs(root, Number(id));
  if (!inside(profile, root) || relative(root, profile) !== join(`agent-${Number(id)}`, "profile")) return false;
  rmSync(profile, { recursive: true, force: true });
  rmSync(state, { force: true });
  return true;
};

const inside = (path, dir) => {
  const rel = relative(dir, path);
  return rel !== "" && !rel.startsWith("..") && !isAbsolute(rel);
};

// The screenshots of a browser tool's result, as files of its output dir: the ones it saved and links in its text
// ("[Screenshot of viewport](/…/out/page-….png)"), else its image blocks written there. Paths only: the events stay
// small, the app loads the files.
export const resultImages = (content, out, name = "shot") => {
  if (!out || !Array.isArray(content)) return [];
  const text = content.map((b) => (b.type === "text" ? b.text : "")).join("\n");
  const linked = [...text.matchAll(/\]\((\/[^)\s]+\.(?:png|jpe?g))\)/gi)].map((m) => m[1]).filter((p) => inside(p, out));
  if (linked.length) return [...new Set(linked)];
  return content.filter((b) => b.type === "image").map((b, i) => {
    const data = b.source?.data ?? b.data; // the SDK's (Anthropic) shape, or MCP's
    const mime = b.source?.media_type ?? b.mimeType ?? "image/png";
    if (!data) return null;
    const file = join(out, `${name}-${i}.${mime.includes("jpeg") ? "jpg" : "png"}`);
    mkdirSync(out, { recursive: true });
    writeFileSync(file, Buffer.from(data, "base64"));
    return file;
  }).filter(Boolean);
};

// The page the browser is on, from a tool result's text ("- Page URL: http://…").
export const pageUrl = (text) => String(text ?? "").match(/^- Page URL: (\S+)/m)?.[1] ?? null;
