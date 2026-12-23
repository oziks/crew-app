// What the IDE remembers of the user's answers. v1: permission rules. On a held call the user may answer "toujours
// autoriser ici": the call's kind becomes a rule, and the next calls of that kind run without asking. Some kinds are
// never learnt, whatever they answer: what cannot be undone or speaks for them (force pushes, pushes to main, merges,
// deletes, Notion, Slack and mail writes, sudo...). Every rule is theirs to read and forget (Réglages).
import { OUTWARD, parts, wideDelete } from "./policy.mjs";
import { ui } from "./texts.mjs";

export const SCHEMA = `CREATE TABLE IF NOT EXISTS memories (id INTEGER PRIMARY KEY, kind TEXT NOT NULL, scope TEXT NOT NULL DEFAULT 'global',
  text TEXT NOT NULL, rule TEXT, state TEXT NOT NULL DEFAULT 'active', evidence TEXT, created_at TEXT NOT NULL,
  used_at TEXT, uses INTEGER NOT NULL DEFAULT 0)`;

// Never a rule, even after a yes.
const NEVER = [
  /^git\s+push\b.*(\s(-f|--force|--force-with-lease|--force-if-includes|--delete|-d|--mirror|--all|--tags|--prune)\b|\s\+\S|(\s|:)(main|master)(\s|$))/,
  /^git\s+.*\bremote\s+(add|set-url)\b/,
  /^gh\s+pr\s+(merge|close)\b/,
  /^gh\s+(repo|release|gist|workflow|issue)\b/,
  /^gh\s+api\b.*\s(-X\s*|--method\s+)DELETE\b/i,
  /^(sudo|su|doas|curl|rm|kubectl|helm|terraform|ssh|scp|rsync|launchctl|osascript|shutdown|reboot)\b/,
  /^(npm|pnpm|yarn)\s+(publish|unpublish|deprecate)\b/,
  /^docker\s+(push|login)\b/,
];
// Services that speak for the user or hold the team's truth: their writes always wait for them.
const NEVER_MCP = /notion|slack|gmail|mail|calendar|intercom|linear|github/i;

const prefixOf = (part) => {
  const w = part.split(/\s+/);
  return w[0] === "gh" && w[1] !== "api" ? w.slice(0, 3).join(" ") : w.slice(0, 2).join(" ");
};

// The rule a held call would become, or null when its kind is never learnt.
export const ruleFor = (tool, input = {}, { cwd } = {}) => {
  if (tool === "Bash") {
    const held = parts(input.command ?? "").filter((p) => OUTWARD.some((r) => r.test(p)) || wideDelete(p, cwd));
    if (!held.length || held.some((p) => NEVER.some((r) => r.test(p)))) return null;
    const prefixes = [...new Set(held.map(prefixOf))];
    if (prefixes.length !== 1) return null;
    const [prefix] = prefixes;
    return { rule: { tool, prefix }, text: prefix === "git push" ? "git push (jamais vers main, jamais en force)" : prefix };
  }
  if (tool.startsWith("mcp__") && !NEVER_MCP.test(tool)) return { rule: { tool }, text: tool.split("__").slice(1).join(" · ") };
  return null;
};

// Does an active rule cover this call? Every held part of a command must fall under it, and none be a never.
export const covers = (rule, tool, input = {}, { cwd } = {}) => {
  if (rule.tool !== tool) return false;
  if (tool !== "Bash") return !NEVER_MCP.test(tool);
  const held = parts(input.command ?? "").filter((p) => OUTWARD.some((r) => r.test(p)) || wideDelete(p, cwd));
  return held.length > 0 && held.every((p) => !NEVER.some((r) => r.test(p)) && prefixOf(p) === rule.prefix);
};

// A rule the user gives an agent in passing, in French or English ("lance toujours la stack sur 55001", "ne touche plus
// au statut Notion", "from now on run the stack on 55001", "don't touch the Notion status anymore"): the line to
// propose keeping, or null. Questions and long messages are not rules.
const RULE_WORDS = /\b(toujours|désormais|dorénavant|à chaque fois|à l'avenir|à l’avenir|jamais|always|never|from now on|every time|each time|going forward|in the future|no longer|any ?more)\b|\bne\b[^.?!]{1,40}\bplus\b/i;
export const instructionIn = (text) => {
  const t = String(text ?? "").trim();
  if (t.length < 12 || t.length > 300 || t.endsWith("?") || !RULE_WORDS.test(t)) return null;
  return t;
};

// Where an instruction applies: the agents of the kind it was said to, else every ticket agent.
export const scopeFor = (kind) => (["fix", "analyse", "chat"].includes(kind) ? `agent:${kind}` : "global");
const CAP = 1500;

export const createMemories = (db) => {
  db.exec(SCHEMA);
  const now = () => new Date().toISOString();
  const active = () => db.prepare("SELECT * FROM memories WHERE state = 'active' AND kind = 'permission' ORDER BY id").all()
    .map((m) => ({ ...m, rule: JSON.parse(m.rule) }));
  return {
    list: () => db.prepare("SELECT id, kind, scope, text, state, created_at, used_at, uses FROM memories WHERE state = 'active' ORDER BY id DESC").all(),
    // An instruction the user applied from a "Retenir ?" card; the same words in the same scope are one memory.
    instruct(text, scope = "global") {
      const t = String(text ?? "").trim();
      if (!t) throw Object.assign(new Error("empty instruction"), { status: 400 });
      const same = db.prepare("SELECT id FROM memories WHERE state = 'active' AND kind = 'instruction' AND scope = ? AND text = ?").get(scope, t);
      if (same) return same.id;
      return db.prepare("INSERT INTO memories (kind, scope, text, created_at) VALUES ('instruction', ?, ?, ?) RETURNING id").get(scope, t, now()).id;
    },
    // The instructions an agent of this kind starts with, the most recent first, within a small budget.
    instructions(kind) {
      const rows = db.prepare(`SELECT id, text FROM memories WHERE state = 'active' AND kind = 'instruction' AND scope IN ('global', ?)
        ORDER BY id DESC`).all(`agent:${kind}`);
      const kept = [];
      let size = 0;
      for (const r of rows) {
        if (size + r.text.length > CAP) break;
        kept.push(r);
        size += r.text.length;
      }
      if (kept.length) db.prepare(`UPDATE memories SET uses = uses + 1, used_at = ? WHERE id IN (${kept.map(() => "?").join(",")})`).run(now(), ...kept.map((r) => r.id));
      return kept.map((r) => r.text);
    },
    // The rule that lets this call through, counted as used.
    match(tool, input, ctx) {
      const m = active().find((r) => covers(r.rule, tool, input, ctx));
      if (m) db.prepare("UPDATE memories SET uses = uses + 1, used_at = ? WHERE id = ?").run(now(), m.id);
      return m ?? null;
    },
    // The user's "toujours autoriser ici" on a held call: its rule, once (the same rule again is the same memory).
    remember(tool, input, ctx, evidence) {
      const r = ruleFor(tool, input, ctx);
      if (!r) throw Object.assign(new Error(ui("cette action ne s’apprend pas : elle attendra toujours ton accord", "this action cannot be learned: it will always wait for your approval")), { status: 400 });
      const json = JSON.stringify(r.rule);
      const same = db.prepare("SELECT id FROM memories WHERE state = 'active' AND rule = ?").get(json);
      if (same) return same.id;
      return db.prepare("INSERT INTO memories (kind, text, rule, evidence, created_at) VALUES ('permission', ?, ?, ?, ?) RETURNING id")
        .get(r.text, json, evidence ?? null, now()).id;
    },
    forget: (id) => void db.prepare("UPDATE memories SET state = 'forgotten' WHERE id = ?").run(id),
  };
};
