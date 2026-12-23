// Demo mode (ENGINE_DEMO=<script.json>): the engine runs as usual, only the model is scripted. Each agent plays the
// timeline its script gives for its kind and ticket: assistant text, tool calls (through the engine's real canUseTool,
// and its real MCP servers for mcp__crew__* or mcp__pilot__*), tool results, screenshots, then the turn's result.
// GitHub is scripted too: a fake `gh pr view` behind the real PR watch, so a red CI reaches the engine as it would.
// Notion is scripted the same way: a change to a ticket's page, stored by the poller's own functions.
// Nothing here talks to Anthropic, GitHub or Notion. Only server.mjs loads it, and only in demo mode.
import { readFileSync } from "node:fs";
import { dirname, isAbsolute, join, resolve } from "node:path";

const sleep = (ms) => new Promise((r) => setTimeout(r, Math.max(0, ms)));

// "{{save.path}}" in a step's strings: a value an earlier tool result returned (start_agent's agent_id…), or the
// agent's own context: {{cwd}}, {{agent}}, {{topic}}.
export const fill = (value, vars) => {
  if (typeof value === "string") {
    const whole = value.match(/^\{\{([\w.]+)\}\}$/);
    const get = (path) => path.split(".").reduce((o, k) => (o == null ? undefined : o[k]), vars);
    if (whole && get(whole[1]) !== undefined) return get(whole[1]); // a number stays a number
    return value.replace(/\{\{([\w.]+)\}\}/g, (m, path) => String(get(path) ?? m));
  }
  if (Array.isArray(value)) return value.map((v) => fill(v, vars));
  if (value && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, fill(v, vars)]));
  return value;
};

// The timeline an agent plays: its kind and ticket's, else its kind's, else none (a short default turn). child: true
// for a pilot's children only, false for the others; unset, either.
export const timelineFor = (script, { kind, topic, child = false }) => {
  const fits = (t) => t.kind === kind && (t.child == null || t.child === child);
  return (script.agents ?? []).find((t) => fits(t) && t.topic === topic) ?? (script.agents ?? []).find((t) => fits(t) && t.topic == null) ?? null;
};

// The turn a message starts: the first unplayed one whose `on` matches it, else the next unplayed one without `on`.
export const pickTurn = (turns, played, text) => {
  const open = turns.map((t, i) => ({ t, i })).filter(({ i }) => !played.has(i));
  const hit = open.find(({ t }) => t.on && new RegExp(t.on, "i").test(text)) ?? open.find(({ t }) => !t.on);
  return hit ?? null;
};

// A tool call to one of the engine's in-process MCP servers (createSdkMcpServer), through a real MCP client.
const mcpCaller = () => {
  const clients = new Map();
  return async (server, name, args) => {
    if (!clients.has(server)) {
      const [{ InMemoryTransport }, { Client }] = await Promise.all([
        import("@modelcontextprotocol/sdk/inMemory.js"), import("@modelcontextprotocol/sdk/client/index.js")]);
      const [a, b] = InMemoryTransport.createLinkedPair();
      await server.instance.connect(a);
      const client = new Client({ name: "crew-demo", version: "1" });
      await client.connect(b);
      clients.set(server, client);
    }
    return clients.get(server).callTool({ name, arguments: args });
  };
};

const textOf = (content) => (Array.isArray(content) ? content.map((b) => (b.type === "text" ? b.text : "")).join("") : String(content ?? ""));

// The scripted SDK `query`. agentOf(id) -> { kind, topic_id, parent_id } (the engine's agents table). base: where images live.
// speed: delays multiplied by it (tests run at 0).
export const scriptedQuery = (script, { agentOf, base = ".", speed = 1, world = null } = {}) => {
  const played = new Map(); // agent id -> Set of its turns played (kept across resumes)
  return ({ prompt, options }) => {
    const id = Number(options.env?.NOTION_INBOX_AGENT);
    const agent = agentOf(id) ?? {};
    const timeline = timelineFor(script, { kind: agent.kind, topic: agent.topic_id, child: agent.parent_id != null });
    const done = played.get(id) ?? new Set();
    played.set(id, done);
    const call = mcpCaller();
    const vars = { cwd: options.cwd, agent: id, topic: agent.topic_id };
    const signal = options.abortController?.signal;
    let n = 0;
    const toolId = () => `toolu_demo_${id}_${++n}`;
    const wait = (ms) => sleep((ms ?? 0) * speed);

    async function* play(steps) {
      for (const raw of steps) {
        if (signal?.aborted) return;
        const step = fill(raw, vars);
        if (step.wait != null) { await wait(step.wait); continue; }
        if (step.think != null) {
          yield { type: "assistant", parent_tool_use_id: null, message: { content: [{ type: "thinking", thinking: "" }], usage: { output_tokens: 40 } } };
          await wait(step.think);
          continue;
        }
        if (step.say != null) {
          // Written at a reading pace before it lands: the spinner says it thinks meanwhile.
          await wait(step.ms ?? Math.min(2400, 300 + step.say.length * 6));
          yield { type: "assistant", parent_tool_use_id: null, message: { content: [{ type: "text", text: step.say }], usage: { output_tokens: Math.ceil(step.say.length / 4) } } };
          await wait(step.after ?? 0);
          continue;
        }
        if (step.gh != null) { await world?.github(step.gh); continue; }
        if (step.tool != null) {
          const tid = toolId();
          const input = step.input ?? {};
          yield { type: "assistant", parent_tool_use_id: null, message: { content: [...(step.text ? [{ type: "text", text: step.text }] : []),
            { type: "tool_use", id: tid, name: step.tool, input }], usage: { output_tokens: 60 } } };
          const verdict = await options.canUseTool(step.tool, input, { signal });
          let content, isError = false;
          if (verdict.behavior !== "allow") {
            content = [{ type: "text", text: verdict.message ?? "refusé" }];
            isError = true;
          } else {
            await wait(step.ms ?? 400);
            const [, server, name] = step.tool.match(/^mcp__([^_]+(?:_[^_]+)*)__(.+)$/) ?? [];
            const sdk = server && options.mcpServers?.[server];
            if (sdk?.type === "sdk") {
              const r = await call(sdk, name, verdict.updatedInput ?? input);
              content = r.content;
              isError = Boolean(r.isError);
            } else {
              content = [{ type: "text", text: step.result ?? "" }];
              isError = Boolean(step.error);
            }
            if (step.image) {
              const file = isAbsolute(step.image) ? step.image : join(base, step.image);
              content = [...content, { type: "image", source: { type: "base64", media_type: "image/png", data: readFileSync(file).toString("base64") } }];
            }
          }
          if (step.save) { try { vars[step.save] = JSON.parse(textOf(content)); } catch { vars[step.save] = textOf(content); } }
          yield { type: "user", parent_tool_use_id: null, message: { content: [{ type: "tool_result", tool_use_id: tid, is_error: isError, content }] } };
          await wait(step.after ?? 0);
        }
      }
    }

    return (async function* () {
      yield { type: "system", subtype: "init", model: script.model ?? "claude-demo", session_id: options.forkSession ? `${options.resume}-fork` : options.sessionId ?? options.resume };
      for await (const m of prompt) {
        if (signal?.aborted) return;
        const text = textOf(m.message?.content);
        const started = Date.now();
        const hit = timeline ? pickTurn(timeline.turns ?? [], done, text) : null;
        if (hit) done.add(hit.i);
        yield* play(hit?.t.steps ?? script.fallback ?? [{ say: "C'est noté." }]);
        if (signal?.aborted) return;
        yield { type: "result", subtype: "success", total_cost_usd: 0, num_turns: 1, duration_ms: Date.now() - started };
      }
    })();
  };
};

// GitHub as the demo sees it: each PR's `gh pr view` JSON, changed by the script; read by the real PR watch.
export const createWorld = (initial = {}) => {
  const prs = new Map(Object.entries(initial));
  let watch = null;
  return {
    read: async (url) => {
      if (!prs.has(url)) throw new Error(`demo: no PR ${url}`);
      return prs.get(url);
    },
    bind(w) { watch = w; },
    // A change to a PR (checks, state, head…), then a pass of the watch, as its 5-minute timer would.
    async github({ url, ...change }) {
      prs.set(url, { ...(prs.get(url) ?? {}), ...change });
      await watch?.tick();
    },
  };
};

// Notion as the demo sees it: a teammate (or Notion's own automation) changed a ticket's page. The poller would read
// that on its next pass; here the script hands it over, and the poller's functions store it (snapshot, status column,
// the event in the ticket's log). { page, status, event: { kind, detail } }.
export const notionChange = (db, { page, status, event }, { recordTopic, syncTopicStatus, now = new Date().toISOString() }) => {
  const row = db.prepare("SELECT snapshot FROM pages WHERE id = ?").get(page);
  const snap = { ...(row ? JSON.parse(row.snapshot) : {}), ...(status ? { Status: { type: "status", value: status } } : {}) };
  db.prepare("INSERT INTO pages (id, snapshot) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET snapshot = excluded.snapshot").run(page, JSON.stringify(snap));
  const t = db.prepare("SELECT title, url FROM topics WHERE page_id = ? ORDER BY id DESC").get(page);
  if (event && t) recordTopic(db, { page: { id: page }, title: t.title, url: t.url, events: [event], now });
  syncTopicStatus(db, page, snap);
};

export const loadScript = (file) => {
  const script = JSON.parse(readFileSync(file, "utf8"));
  return { script, base: resolve(dirname(file), script.images ?? ".") };
};

// The rest of the engine's outside world in demo mode: a fixed plan usage, and summaries that never call a model.
export const demoUsage = (script) => async () => script.usage ?? { seven_day: { percent: 34, resets_at: null }, five_hour: { percent: 12, resets_at: null } };
export const demoAsk = (script) => async (prompt) => {
  const title = prompt.match(/^Title: (.*)$/m)?.[1] ?? "";
  const s = script.summaries?.[title];
  return JSON.stringify({ summary: s ?? (script.lang === "en" ? `Ticket “${title}”.` : `Ticket « ${title} ».`), since: null });
};
