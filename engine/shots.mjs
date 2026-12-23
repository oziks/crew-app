// A ticket's screenshots, across its engine agents, newest first: what the app's gallery shows. Each one is a file an
// agent's test browser wrote (browser.mjs), linked to the tool_result event that brought it (engine.mjs). Its caption
// is read back from the agent's own events: the page it was on (the last URL a browser call opened or reported) and
// the step that led there (the browser call before the screenshot), plus the verify card it was playing, if any, and the
// prompt of its turn: the message that started it (the user's, Crew's or a pilot's; the opening context before any).
import { existsSync } from "node:fs";
import { pageUrl } from "./browser.mjs";
import { ui } from "./texts.mjs";

const BROWSER = "mcp__browser__browser_";
const PROMPT = 90; // a prompt in one line: what the viewer says under its title
const quote = (s, n = 60) => {
  const t = String(s ?? "").replace(/\s+/g, " ").trim();
  return t.length > n ? `${t.slice(0, n - 1)}…` : t;
};

// A message in one line: its first, cut; an ellipsis says more follows (a scenario's steps, a context's rules).
const firstLine = (s) => {
  const lines = String(s ?? "").split("\n").map((l) => l.trim()).filter(Boolean);
  const line = quote(lines[0], PROMPT);
  return lines.length > 1 && !line.endsWith("…") ? `${line}…` : line;
};

// What a browser call did, in a line: the caption's step. null: a call that shows nothing (a snapshot, a resize…).
export const stepOf = (name, input = {}) => {
  switch (name.slice(BROWSER.length)) {
    case "navigate": return ui("Ouvre la page", "Opens the page");
    case "navigate_back": return ui("Revient à la page précédente", "Goes back to the previous page");
    case "click": return input.doubleClick ? ui(`Double-clic sur « ${quote(input.element)} »`, `Double-clicks “${quote(input.element)}”`)
      : ui(`Clic sur « ${quote(input.element)} »`, `Clicks “${quote(input.element)}”`);
    case "type": return ui(`Saisit « ${quote(input.text, 40)} »${input.element ? ` dans ${quote(input.element, 40)}` : ""}`,
      `Types “${quote(input.text, 40)}”${input.element ? ` in ${quote(input.element, 40)}` : ""}`);
    case "fill_form": return ui("Remplit le formulaire", "Fills the form");
    case "select_option": return ui(`Choisit « ${quote([].concat(input.values ?? []).join(", "), 40)} »${input.element ? ` dans ${quote(input.element, 40)}` : ""}`,
      `Picks “${quote([].concat(input.values ?? []).join(", "), 40)}”${input.element ? ` in ${quote(input.element, 40)}` : ""}`);
    case "hover": return ui(`Survole « ${quote(input.element)} »`, `Hovers “${quote(input.element)}”`);
    case "press_key": return ui(`Appuie sur ${quote(input.key, 20)}`, `Presses ${quote(input.key, 20)}`);
    case "drag": return ui(`Glisse « ${quote(input.startElement, 30)} » vers « ${quote(input.endElement, 30)} »`, `Drags “${quote(input.startElement, 30)}” to “${quote(input.endElement, 30)}”`);
    case "file_upload": return ui("Envoie un fichier", "Uploads a file");
    case "wait_for": return input.text ? ui(`Attend « ${quote(input.text, 40)} »`, `Waits for “${quote(input.text, 40)}”`) : null;
    default: return null;
  }
};

// The path of a page's URL, its query kept: what tells two pages of one app apart.
export const pathOf = (url) => {
  try {
    const u = new URL(url);
    return u.pathname + u.search + u.hash;
  } catch { return null; }
};

// exists: a file still there (tests pass their own). label: the SQL of an agent's default name (Engine.LABEL).
export const topicShots = (db, topicId, { exists = existsSync, label = "NULL" } = {}) => {
  const agents = db.prepare(`SELECT a.id, a.kind, coalesce(p.name, ${label}) AS label FROM agents a
    LEFT JOIN pilots p ON p.agent_id = a.id WHERE a.topic_id = ? AND a.host = 'engine'`).all(topicId);
  if (!agents.length) return [];
  const byId = new Map(agents.map((a) => [a.id, a]));
  // Only the events a caption is made of: browser calls, results with a screenshot or a page URL, verify cards, and
  // the messages that start a turn.
  const events = db.prepare(`SELECT agent_id, seq, type, data, at FROM agent_events
    WHERE agent_id IN (SELECT value FROM json_each(?)) AND (
      (type = 'tool' AND json_extract(data, '$.name') LIKE '${BROWSER}%')
      OR (type = 'tool_result' AND (json_extract(data, '$.images') IS NOT NULL OR json_extract(data, '$.preview') LIKE '%- Page URL: %'))
      OR type IN ('proposal', 'proposal_answer', 'user', 'context'))
    ORDER BY agent_id, seq`).all(JSON.stringify(agents.map((a) => a.id)));
  const shots = [];
  let agent = null;
  let state;
  for (const e of events) {
    if (e.agent_id !== agent) {
      agent = e.agent_id;
      state = { url: null, step: null, calls: new Map(), verifies: new Map(), verify: null, prompt: null };
    }
    const d = JSON.parse(e.data);
    // A turn's prompt: the last message before the screenshot; before any, the opening context (a free agent's).
    if (e.type === "user" || (e.type === "context" && !state.prompt)) {
      const text = firstLine(d.text);
      if (text) state.prompt = { text, seq: e.seq };
    } else if (e.type === "tool") {
      state.calls.set(d.id, d);
      if (d.name === `${BROWSER}navigate` && d.input?.url) state.url = d.input.url;
      const step = stepOf(d.name, d.input ?? {});
      if (step) state.step = step;
    } else if (e.type === "proposal") {
      const v = (d.actions ?? []).find((a) => a.op === "verify");
      if (v) state.verifies.set(d.id, v.title?.trim() || quote(String(v.text ?? "").split("\n")[0], 50));
    } else if (e.type === "proposal_answer") {
      if (d.applied && state.verifies.has(d.proposal_id)) state.verify = state.verifies.get(d.proposal_id);
    } else if (e.type === "tool_result") {
      state.url = pageUrl(d.preview) ?? state.url;
      const call = state.calls.get(d.tool_use_id);
      (d.images ?? []).forEach((path, i) => {
        if (typeof path !== "string" || !exists(path)) return;
        const a = byId.get(e.agent_id);
        shots.push({ agent_id: a.id, kind: a.kind, label: a.label ?? null, seq: e.seq, index: i, at: e.at, path,
          url: state.url, page: state.url ? pathOf(state.url) : null, step: state.step, verify: state.verify,
          full_page: Boolean(call?.input?.fullPage), element: call?.input?.element ?? null,
          prompt: state.prompt?.text ?? null, prompt_seq: state.prompt?.seq ?? null });
      });
    }
  }
  return shots.sort((a, b) => b.at.localeCompare(a.at) || b.agent_id - a.agent_id || b.seq - a.seq || b.index - a.index);
};
