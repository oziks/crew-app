// The engine's local API, for the IDE app: 127.0.0.1 only, every request with the bearer token of
// ~/.notion-inbox/engine.json (written at start, mode 600).
//   GET  /health                              GET  /agents
//   POST /agents {topic_id, kind, brief?}              GET  /agents/:id/events?after=SEQ
//   POST /agents/:id/messages {text}           POST /agents/:id/answers/:request {allow, message?, input?}
//   POST /agents/:id/stop                      GET  /events (server-sent events: every new agent event)
//   POST /agents/:id/adopt (a Rex agent, continued by the engine)
//   POST /agents/:id/fresh (the user's « Repartir à neuf » on a long session: a new agent on the ticket, seeded with a recap)
//   GET /assistants  POST /assistants {brief?} (a new conversation, or the empty one)  PUT /assistants/:id {title}
//   POST /assistants/:id/archive  POST /assistants/:id/reopen (its next message resumes its session)
//   POST /assistant {brief?, fresh?} (the assistant conversation the user last used, made if none; fresh: a new one; the brief goes with the user's first message)  POST /agents/:id/proposals/:p {applied} (a card answered)
//   POST /pilots {topic_ids, text, name?, query?}  GET /pilots/:id (its queue)  POST /pilots/:id {parallel?, paused?}
//   GET|PUT|DELETE /topics/:id/reminder {kind: date|prod, due_at, text}  GET|PUT /settings {key: value}
//   GET|PUT /topics/:id/note {text} (the user's context on a ticket, added to every agent started on it)
//   GET  /topics/:id/shots (its agents' screenshots, newest first, captioned: the app's gallery)
//   GET  /topics/:id/branch (its agent's branch before a PR: name, commits ahead, pushed or not; null without git)
//   GET  /sites (the test browser's sites)  DELETE /sites/:host/session  DELETE /sites/:host/autonomy
//   GET  /bases (the watched Notion databases)  POST /tickets {base, title} (a ticket, now) | {summary} (an agent's draft)
//   GET  /statuses (each Notion database's statuses and roles)  PUT /statuses/:db {doing?, review?, next_deploy?} ("" none, null the guess)
//   POST /topics/:id/status {status, role?, agent_id?} (a notion_status card applied: the ticket's status written to Notion)
//   GET  /cleanup (dry: what the daily pass would free, finished tickets 30 days on, and the worktrees it keeps)
//   GET  /models (each use's model and effort: default, the user's, applied)  PUT /models/:use {model?, effort?} ("" the default)
import { randomBytes, timingSafeEqual } from "node:crypto";
import { execFile } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { branchOf, ticketCwd } from "./branch.mjs";
import { choiceFor, listModels, setModel } from "./models.mjs";
import { fixCommand, userName } from "../config.mjs";
import { USER_KEY } from "./assistants.mjs";

// The user, as the prompts name them (config "name").
const NAME = userName();
// A full fix, as the propose tool names it: the user's own command when set (config "commands.fix").
const FIX = fixCommand() ?? "la correction";

const json = (res, status, body) => {
  res.writeHead(status, { "content-type": "application/json" });
  res.end(JSON.stringify(body));
};

const readBody = async (req) => {
  let raw = "";
  for await (const chunk of req) {
    raw += chunk;
    if (raw.length > 1_000_000) throw Object.assign(new Error("body too large"), { status: 413 });
  }
  try { return raw ? JSON.parse(raw) : {}; } catch { throw Object.assign(new Error("invalid JSON"), { status: 400 }); }
};

// A ticket summary's model and effort (models.mjs): Opus, low effort, unless the user chose otherwise.
export const summaryOptions = (db) => {
  const { model, effort } = choiceFor(db, "summary");
  return { model, effort };
};

// demo: the demo mode's scripted world (engine/demo.mjs), its triggers played on POST /demo/:name; null: no such route.
// phone: Crew on the user's phone (phone.mjs), switched on and paired from the settings; null: none (test engines).
export const createApi = (engine, { token, summaries = null, usage = null, tickets = null, reminders = null, settings = null, demo = null, phone = null, notifications = null }) => {
  const clients = new Set();
  const expected = Buffer.from(`Bearer ${token}`);
  const authorized = (req) => {
    const got = Buffer.from(req.headers.authorization ?? "");
    return got.length === expected.length && timingSafeEqual(got, expected);
  };
  const broadcast = (event) => {
    for (const res of clients) res.write(`id: ${event.agent_id}:${event.seq}\ndata: ${JSON.stringify(event)}\n\n`);
  };

  const server = createServer(async (req, res) => {
    try {
      if (!authorized(req)) return json(res, 401, { error: "unauthorized" });
      const url = new URL(req.url, "http://localhost");
      const path = url.pathname.split("/").filter(Boolean);
      const id = Number(path[1]);
      const route = `${req.method} /${path.map((p, i) => (i === 1 || i === 3 ? ":" : p)).join("/")}`;
      switch (route) {
        case "GET /health": return json(res, 200, { ok: true });
        case "GET /agents": return json(res, 200, { agents: engine.list() });
        case "POST /agents": {
          const { topic_id: topicId, kind, text, brief, message } = await readBody(req);
          return json(res, 201, { id: await engine.start({ topicId: topicId == null ? null : Number(topicId), kind, text, brief, message, background: true }) });
        }
        case "GET /agents/:/events": return json(res, 200, { events: engine.events(id, Number(url.searchParams.get("after") ?? 0)) });
        // Through the API it is the user writing (the app); the pilot sends with from "pilot", in the engine.
        case "POST /agents/:/messages": {
          // brief: the day's brief, for an assistant conversation (it goes once a day with the user's first message).
          const { text, brief } = await readBody(req);
          engine.send(id, text, brief ? { from: USER_KEY, brief } : { from: USER_KEY });
          return json(res, 202, { ok: true });
        }
        case "POST /agents/:/answers/:": engine.answer(id, path[3], await readBody(req)); return json(res, 202, { ok: true });
        case "POST /agents/:/stop": engine.stop(id); return json(res, 202, { ok: true });
        // What the IDE remembers of the user's answers: read, and forgotten on their word.
        case "GET /memories": return json(res, 200, { memories: engine.memories.list() });
        case "DELETE /memories/:": engine.memories.forget(id); return json(res, 200, { ok: true });
        case "POST /memories": {
          const { text, scope } = await readBody(req);
          return json(res, 201, { id: engine.memories.instruct(text, scope) });
        }
        // The test browser's sites (sessions the user logged into, autonomy they gave): listed, each forgotten on their word.
        case "GET /sites": return json(res, 200, { sites: engine.sites?.list() ?? [] });
        case "DELETE /sites/:/session": engine.sites?.forgetSession(decodeURIComponent(path[1])); return json(res, 200, { ok: true });
        case "DELETE /sites/:/autonomy": engine.sites?.revoke(decodeURIComponent(path[1])); return json(res, 200, { ok: true });
        case "POST /agents/:/adopt": return json(res, 200, { id: await engine.adopt(id) });
        case "POST /agents/:/fresh": return json(res, 201, { id: await engine.fresh(id) });
        // The user's conversations with Crew: listed, made, named, archived and reopened (session kept).
        case "GET /assistants": return json(res, 200, { assistants: engine.assistants() });
        case "POST /assistants": return json(res, 201, { id: engine.assistant((await readBody(req)).brief, { fresh: true }) });
        case "PUT /assistants/:": return json(res, 200, engine.renameAssistant(id, (await readBody(req)).title));
        case "POST /assistants/:/archive": return json(res, 200, engine.archiveAssistant(id));
        case "POST /assistants/:/reopen": return json(res, 200, engine.reopenAssistant(id));
        case "POST /assistant": {
          // fresh: a new conversation; else the one the user last used.
          const { brief, fresh } = await readBody(req);
          return json(res, 200, { id: fresh ? engine.assistant(brief, { fresh: true }) : engine.assistant(brief) });
        }
        case "POST /agents/:/proposals/:": {
          // then: what the proposing agent is to do now (a verify or a CI fix it plays itself), said with the answer.
          // always: an autonomy card's "toujours" (every agent) over its "cette fois" (this agent).
          const { applied, then, always } = await readBody(req);
          await engine.answerProposal(id, path[3], applied, { then, always });
          return json(res, 200, { ok: true });
        }
        case "POST /pilots": {
          const { topic_ids: topicIds, text, name, query } = await readBody(req);
          return json(res, 201, { id: await engine.startPilot({ topicIds, text, name, query }) });
        }
        case "GET /pilots/:": return json(res, 200, { ...engine.pilotInfo(id), items: engine.queue(id) });
        case "POST /pilots/:": return json(res, 200, engine.setPilot(id, await readBody(req)));
        case "GET /bases":
          if (!tickets) return json(res, 404, { error: "no tickets" });
          return json(res, 200, { bases: await tickets.bases() });
        case "POST /tickets": {
          // A title makes one ticket at once; a longer text goes to an agent that drafts tickets and waits for a go.
          const { base, title, summary } = await readBody(req);
          if (summary != null) return json(res, 201, { id: await engine.draftTickets(summary) });
          if (!tickets) return json(res, 404, { error: "no tickets" });
          return json(res, 201, await tickets.create({ base, title }));
        }
        case "GET /usage":
          if (!usage) return json(res, 404, { error: "no usage" });
          return json(res, 200, await usage());
        case "GET /topics/:/reminder": return json(res, 200, { reminder: reminders?.get(id) ?? null });
        case "PUT /topics/:/reminder": return json(res, 200, { reminder: reminders.set(id, await readBody(req)) });
        case "DELETE /topics/:/reminder": reminders.clear(id); return json(res, 200, { reminder: null });
        // Crew notifies when a ticket enters À moi: logged here and pushed to the phone (a request is pushed already,
        // as it happens); Crew says it is alive so the poller and the reminders stay quiet meanwhile.
        case "POST /notifications": {
          if (!notifications) return json(res, 404, { error: "no notifications" });
          const { topic_ids: topicIds = [], title, body = "", mac = "shown", push = true } = await readBody(req);
          if (!title) return json(res, 400, { error: "title" });
          const sent = push && phone?.push ? phone.push({ title, body, tag: `crew:${topicIds.join(",")}`, url: "/" }) : 0;
          return json(res, 201, { id: notifications.log({ source: "crew", topicIds, title, body, mac, phone: sent }), phone: sent });
        }
        case "GET /notifications": return json(res, 200, { notifications: notifications?.recent(url.searchParams.get("limit")) ?? [] });
        case "POST /notifier-alive": notifications?.alive(); return json(res, 200, { ok: true });
        case "GET /settings": return json(res, 200, { settings: settings.get() });
        case "PUT /settings": return json(res, 200, { settings: settings.put(await readBody(req)) });
        case "GET /models": return json(res, 200, listModels(engine.db));
        // Crew on the phone: its state and paired phones, on or off, a pairing code, a phone removed.
        case "GET /phone": return phone ? json(res, 200, phone.state()) : json(res, 404, { error: "no phone here" });
        case "PUT /phone": {
          if (!phone) return json(res, 404, { error: "no phone here" });
          const { on } = await readBody(req);
          return json(res, 200, phone.turn(Boolean(on)));
        }
        case "POST /phone-code": return phone ? json(res, 201, phone.code()) : json(res, 404, { error: "no phone here" });
        case "DELETE /phones/:": phone?.remove(id); return json(res, 200, { ok: true });
        case "GET /cleanup": return json(res, 200, await (await import("./cleanup.mjs")).cleanup(engine.db, { dry: true }));
        case "PUT /models/:": return json(res, 200, { use: setModel(engine.db, decodeURIComponent(path[1]), await readBody(req)) });
        case "GET /statuses":
          if (!engine.statuses) return json(res, 200, { databases: [] });
          return json(res, 200, { databases: await engine.statuses.databases() });
        case "PUT /statuses/:":
          if (!engine.statuses) return json(res, 404, { error: "Notion n'est pas branché sur ce moteur" });
          return json(res, 200, { database: await engine.statuses.setRoles(decodeURIComponent(path[1]), await readBody(req)) });
        case "POST /topics/:/status": {
          const { status, role, agent_id: agentId } = await readBody(req);
          if (!status?.trim()) return json(res, 400, { error: "status vide" });
          return json(res, 200, await engine.setNotionStatus(id, status.trim(), { role: role ?? null, agentId: agentId == null ? null : Number(agentId) }));
        }
        case "GET /topics/:/note": return json(res, 200, { text: engine.note(id) });
        case "PUT /topics/:/note": engine.setNote(id, (await readBody(req)).text); return json(res, 200, { text: engine.note(id) });
        case "GET /topics/:/shots": return json(res, 200, { shots: engine.shots(id) });
        case "GET /topics/:/branch": return json(res, 200, { branch: await branchOf(ticketCwd(engine.db, id)) });
        case "GET /topics/:/summary":
          if (!summaries) return json(res, 404, { error: "no summaries" });
          return json(res, 200, summaries.get(id));
        case "POST /demo/:":
          if (!demo) return json(res, 404, { error: "not found" });
          await demo.trigger(decodeURIComponent(path[1]));
          return json(res, 200, { ok: true });
        case "GET /events": {
          res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive" });
          res.write(": connected\n\n");
          clients.add(res);
          const ping = setInterval(() => res.write(": ping\n\n"), 20_000);
          req.on("close", () => { clearInterval(ping); clients.delete(res); });
          return;
        }
        default: return json(res, 404, { error: "not found" });
      }
    } catch (e) {
      json(res, e.status ?? 500, { error: String(e.message ?? e) });
    }
  });
  return { server, broadcast };
};

// A pilot's tools, as an in-process MCP server bound to that pilot: its engine methods, answers as JSON text, errors
// as tool errors the pilot reads.
export const pilotTools = async ({ createSdkMcpServer, tool }) => {
  const { z } = await import("zod");
  const reply = (fn) => async (args) => {
    try {
      const out = await fn(args);
      return { content: [{ type: "text", text: JSON.stringify(out ?? { ok: true }, null, 1) }] };
    } catch (e) {
      return { content: [{ type: "text", text: String(e.message ?? e) }], isError: true };
    }
  };
  return (engine, id) => createSdkMcpServer({
    name: "pilot",
    tools: [
      tool("list_queue", "La file du pilote, dans l'ordre : chaque ticket, son état dans la file (todo, started, handled, skipped), son agent et sa note.",
        {}, reply(() => ({ ...engine.pilotInfo(id), items: engine.queue(id) }))),
      tool("set_plan", `Enregistre ton plan, que ${NAME} voit dans la file : pour chaque ticket sa vague (1, 2…), sa zone (fichiers ou dossiers du repo qu'il touchera, chemins relatifs) et after (le ticket de la même zone dont il part, traité avant lui).`,
        { items: z.array(z.object({ topic_id: z.number(), wave: z.number(), area: z.array(z.string()), after: z.number().optional() })) },
        reply((a) => engine.pilotPlan(id, a))),
      tool("start_agent", `Lance un agent sur un ticket de la file (plusieurs topic_ids : un seul agent pour des tickets de même cause, rattaché au premier). area : sa zone (sinon celle du plan). instructions : la consigne et la note sur les tickets précédents utiles. Refusé si la zone chevauche celle d'un agent en cours, si son ticket after n'est pas traité, si le plafond fixé par ${NAME} est atteint ou la file en pause.`,
        { topic_ids: z.array(z.number()).min(1), kind: z.enum(["fix", "analyse"]).default("fix"), instructions: z.string(), area: z.array(z.string()).optional() },
        reply(async (a) => ({ agent_id: await engine.pilotStart(id, a) }))),
      tool("agent_result", "L'état d'un de tes agents, ses deux derniers messages et les PR de son ticket.",
        { agent_id: z.number() }, reply((a) => engine.pilotResult(id, a.agent_id))),
      tool("message_agent", "Écris à un de tes agents (il le reçoit comme une consigne du pilote).",
        { agent_id: z.number(), text: z.string() }, reply((a) => engine.pilotMessage(id, a.agent_id, a.text))),
      tool("login", `Ton navigateur de test est sur une page de connexion d'un autre site : montre à ${NAME} une carte « Me connecter », il se connecte lui-même dans une fenêtre à part, puis Crew te dit que ta session est chargée. url : l'URL http(s) de la page de connexion ; topic_id : le ticket de la file que tu vérifies ; reason : pourquoi, une ligne.`,
        { url: z.string(), topic_id: z.number(), reason: z.string().optional() }, reply((a) => engine.pilotLogin(id, a))),
      tool("mark_ticket", "Marque un ticket de la file : handled (traité, note : la PR ou le résultat) ou skipped (passé, note : pourquoi). Libère sa place dans le rythme.",
        { topic_id: z.number(), state: z.enum(["handled", "skipped"]), note: z.string().optional() },
        reply((a) => engine.pilotMark(id, a))),
    ],
  });
};

// The assistant's tools, bound to its agent: the inbox read whole or one ticket, and cards the user applies themselves.
export const assistantTools = async ({ createSdkMcpServer, tool }) => {
  const { z } = await import("zod");
  const reply = (fn) => async (args) => {
    try {
      return { content: [{ type: "text", text: JSON.stringify(await fn(args), null, 1) }] };
    } catch (e) {
      return { content: [{ type: "text", text: String(e.message ?? e) }], isError: true };
    }
  };
  return (engine, id) => createSdkMcpServer({
    name: "assistant",
    tools: [
      tool("inbox_overview", `Les tickets ouverts de ${NAME}, du plus récent au plus ancien : état, statut Notion, non lu, PR (état, CI, review), agents (statut, dernier message), rappel, note de ${NAME}.`,
        {}, reply(() => engine.overview())),
      tool("topic_detail", `Un ticket en entier : journal Notion (fin), note de ${NAME}, rappel, PR, et les derniers messages de ses agents.`,
        { topic_id: z.number() }, reply((a) => engine.topicDetail(a.topic_id))),
      tool("show_tickets", `Montre des tickets à ${NAME} en cartes cliquables, par groupes : l'app dessine chacun avec son état, ses PR et son agent à jour. note : une ligne, ce qu'il faut faire ou ce qui bloque.`,
        { groups: z.array(z.object({ title: z.string(), items: z.array(z.object({ topic_id: z.number(), note: z.string().optional() })).min(1) })).min(1) },
        reply((a) => engine.showTickets(id, a))),
      tool("propose_actions", `Propose à ${NAME} une carte d'actions qu'il applique ou ignore dans l'app (rien ne change avant). op : todo (à faire), doing (en cours), done (terminé), ignored, remind (when = "prod" ou date ISO 8601 avec décalage, text = quoi faire alors), unremind, analyse (lance un agent d'analyse), assign (assigne ${NAME} dans Notion : topic_id, ou url = le lien Notion d'un ticket hors de l'inbox et title = son titre), pilot (lance un pilote : title = son nom, text = la consigne, topic_ids = ses tickets, plus ceux des assign de la carte). reason : pourquoi, une ligne.`,
        { reason: z.string(), actions: z.array(z.object({ topic_id: z.number().optional(), op: z.enum(["todo", "doing", "done", "ignored", "remind", "unremind", "analyse", "assign", "pilot"]),
          when: z.string().optional(), text: z.string().optional(), title: z.string().optional(), url: z.string().optional(), topic_ids: z.array(z.number()).optional() })).min(1) },
        reply((a) => engine.propose(id, a))),
      tool("set_title", `Le titre de cette conversation dans la liste de ${NAME} : 3 à 5 mots, après ta première réponse. Sans effet si ${NAME} l'a nommée lui-même.`,
        { title: z.string() }, reply((a) => engine.setTitle(id, a.title))),
    ],
  });
};

// A ticket agent's own tool: its proposals as cards the user applies or ignores.
export const agentTools = async ({ createSdkMcpServer, tool }) => {
  const { z } = await import("zod");
  return (engine, id) => createSdkMcpServer({
    name: "crew",
    tools: [
      tool("propose", `Montre à ${NAME} une carte qu'il applique ou ignore dans l'app : rien ne change avant. Une carte par intention. op : remind (when = "prod" ou date ISO 8601 avec décalage, heure de Paris ; text = quoi faire alors), unremind, todo, doing, done, ignored (l'état de ton ticket), remember (text = la règle, dans les mots de ${NAME} ; when = "global" ou "agent:fix", "agent:analyse", "agent:chat"), build (confier à un agent dédié un changement de l'outillage de ${NAME}, Crew compris : un outil, une commande, une skill, un bug de Crew ; title = ce qui change, en quelques mots que ${NAME} comprend sans contexte, par ex. « Crew passe les Feature feedback en cours au lancement » ; reason = ce que ${NAME} y gagne ; text = le brief complet pour l'agent qui le fera : dépôt, fichiers, comportement, tests), fix (lance ${FIX} sur le ticket : branche, correctif, tests, PR ; text = ce que l'agent fix doit savoir ou inclure), verify (une vérification dans ton navigateur de test, que tu joues toi-même quand ${NAME} l'applique ; text = le scénario, une étape par ligne ; title = un nom court), fixci (corriger la CI rouge de ta PR, que tu fais toi-même quand ${NAME} l'applique ; text = le test ou le job qui échoue et la cause, une ou deux lignes ; title optionnel), login (ton navigateur est sur une page de connexion d'un autre site : ${NAME} se connecte lui-même dans une fenêtre à part ; text = l'URL http(s) de la page de connexion), autonomy (agir sur un autre site, une fois par site ; text = l'hôte exact puis ce que tu veux y faire, une ligne). topic_id : ton ticket par défaut. reason : pourquoi, une ligne.`,
        { reason: z.string(), actions: z.array(z.object({ op: z.enum(["remind", "unremind", "todo", "doing", "done", "ignored", "remember", "build", "fix", "verify", "fixci", "login", "autonomy"]),
          topic_id: z.number().optional(), when: z.string().optional(), title: z.string().optional(), text: z.string().optional() })).min(1) },
        async (a) => {
          try { return { content: [{ type: "text", text: JSON.stringify(engine.propose(id, a)) }] }; }
          catch (e) { return { content: [{ type: "text", text: String(e.message ?? e) }], isError: true }; }
        }),
    ],
  });
};

export const BROWSER_DIR = process.env.ENGINE_BROWSER_DIR ?? join(homedir(), ".notion-inbox", "browser");

// sites: its sessions go into each agent's browser at start (sites.mjs).
export const browserServer = async ({ dir = BROWSER_DIR, headed = process.env.ENGINE_BROWSER_HEADED === "1", sites = null } = {}) => {
  const { browserConfig, removeProfile } = await import("./browser.mjs");
  // dispose(id): an ended agent's sessions removed, under this dir only.
  return Object.assign((_engine, id) => browserConfig(dir, id, { headed, state: sites?.merged() ?? null }), { dispose: (id) => removeProfile(dir, id) });
};

// Wires the real collaborators: the SDK, the worktrees, ticket-action.sh, inbox.db.
// The phone's switch, kept in meta across restarts: on, its servers listen on the LAN; off, nothing does.
const phoneControl = async (engine) => {
  const { createPhones, startPhone } = await import("./phone.mjs");
  const phones = createPhones(engine.db);
  const kept = () => engine.db.prepare("SELECT v FROM meta WHERE k = 'phone.on'").get()?.v === "1";
  let live = null;
  let error = null;
  const start = () => {
    try { live ??= startPhone(engine, phones); error = null; } catch (e) { error = e.message; console.error(`phone: ${e.message}`); }
  };
  if (kept()) start();
  const state = () => ({ on: Boolean(live), error, app_url: live?.appUrl ?? null, setup_url: live?.setupUrl ?? null,
    address: live?.address ?? null, phones: phones.list() });
  return {
    state,
    turn(on) {
      engine.db.prepare("INSERT INTO meta (k, v) VALUES ('phone.on', ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(on ? "1" : "0");
      if (on) start(); else { live?.close(); live = null; }
      return state();
    },
    code() {
      if (!live) throw Object.assign(new Error("Active d'abord le téléphone"), { status: 409 });
      return { ...phones.code(), setup_url: live.setupUrl, app_url: live.appUrl };
    },
    remove: (id) => phones.remove(id),
    push: (message) => live?.push(message) ?? 0, // how many phones it went to
  };
};

const main = async () => {
  const [{ query: sdkQuery, getSessionInfo, getSessionMessages, createSdkMcpServer, tool }, { openDb, createNotion, recordTopic, syncTopicStatus, loadEnv, watchedDbs }, { ensureWorktree }, { Engine }, { Summaries, pageText }, { createStatuses }] = await Promise.all([
    import("@anthropic-ai/claude-agent-sdk"), import("../notion.mjs"), import("./worktree.mjs"), import("./engine.mjs"), import("./summary.mjs"), import("./notion-status.mjs"),
  ]);
  // ENGINE_DEMO=<script.json>: the product demo. The model and GitHub are scripted (demo.mjs), the rest runs as is.
  const demo = process.env.ENGINE_DEMO ? await import("./demo.mjs") : null;
  const scripted = demo?.loadScript(process.env.ENGINE_DEMO);
  const world = demo?.createWorld(scripted.script.github);
  const root = dirname(dirname(fileURLToPath(import.meta.url)));
  const action = promisify(execFile);
  const script = async (args) => (await action(join(root, "ticket-action.sh"), args, { maxBuffer: 4 << 20 })).stdout;
  const token = randomBytes(24).toString("hex");
  const port = Number(process.env.ENGINE_PORT ?? 47821);
  let api;
  const db = openDb();
  try { loadEnv(); } catch { /* no .mcp.json: no watched databases */ }
  // Notion with the user's token, made at the first call. ENGINE_NOTION_FAKE=1: a stand-in that never reaches Notion
  // (fake-notion.mjs), for test engines.
  const fake = process.env.ENGINE_NOTION_FAKE === "1" ? (await import("./fake-notion.mjs")).createFakeNotion({ db }) : null;
  let real = null;
  const notion = fake ?? ((...args) => (real ??= createNotion())(...args));
  // The tickets' Notion statuses (notion-status.mjs): none in demo mode.
  const statuses = demo ? null : createStatuses({ db, notion, watched: watchedDbs });
  // Once: the assistant conversations the day change used to end come back, after a copy of inbox.db (assistants.mjs).
  const { migrateAssistants } = await import("./assistants.mjs");
  const migrated = migrateAssistants(db);
  if (migrated.reopened.length) console.log(`assistants reopened: ${migrated.reopened.join(", ")} (backup ${migrated.backup})`);
  const query = demo ? demo.scriptedQuery(scripted.script, { base: scripted.base, world,
    agentOf: (id) => db.prepare("SELECT kind, topic_id, parent_id FROM agents WHERE id = ?").get(id) }) : sdkQuery;
  const { createSites } = await import("./sites.mjs");
  const browsing = process.env.ENGINE_BROWSER !== "0";
  const sites = browsing ? createSites({ db, dir: BROWSER_DIR }) : null;
  const engine = new Engine({
    db,
    query,
    // ENGINE_WORKTREE_DELAY_MS: a test engine as slow as a first checkout of the real repo, to look at the preparing tab.
    worktree: async (topicId, opts) => {
      if (process.env.ENGINE_WORKTREE_DELAY_MS) await new Promise((r) => setTimeout(r, Number(process.env.ENGINE_WORKTREE_DELAY_MS)));
      return ensureWorktree(topicId, opts);
    },
    prompt: (topicId, kind) => script(["prompt", String(topicId), kind]),
    script,
    onEvent: (e) => api?.broadcast(e), // none yet while the constructor closes what a restart cut short
    sessions: { info: (id) => getSessionInfo(id), messages: (id, dir) => getSessionMessages(id, { dir }) },
    pilotServer: await pilotTools({ createSdkMcpServer, tool }),
    assistantServer: await assistantTools({ createSdkMcpServer, tool }),
    agentServer: await agentTools({ createSdkMcpServer, tool }),
    // Each fix or chat agent's own test browser (Playwright MCP, Chrome headless, its own profile): ENGINE_BROWSER=0 turns
    // it off. ENGINE_BROWSER_DIR: where profiles and screenshots go; ENGINE_BROWSER_HEADED=1 shows its window.
    browserServer: browsing ? await browserServer({ sites }) : null,
    sites,
    rules: demo ? (scripted.script.rules ?? {}) : null,
    statuses,
  });
  // Summaries: one model turn, no tools, outside any repo; the page read with the poller's Notion token.
  const summaries = new Summaries({
    db: engine.db,
    page: async (pageId) => pageText((await notion(`blocks/${pageId}/children?page_size=100`)).results),
    ask: demo ? demo.demoAsk(scripted.script) : async (prompt) => {
      let out = "";
      const q = query({ prompt, options: {
        ...summaryOptions(engine.db), maxTurns: 1, settingSources: [], cwd: homedir(),
        canUseTool: async () => ({ behavior: "deny", message: "no tools for a summary" }),
      } });
      for await (const m of q) if (m.type === "result") out = m.result ?? "";
      return out;
    },
  });
  const { createUsage } = await import("./usage.mjs");
  // Reminders: every minute, date ones when due, prod ones once their PRs are in production (engine/reminders.mjs).
  const { createReminders, settings: readSettings, saveSettings } = await import("./reminders.mjs");
  // In demo mode: no macOS notification, and a clock the demo can move forward (a trigger's `jumpTo`: the next morning).
  let skew = 0;
  const { createNotifications } = await import("./notifications.mjs");
  const notifications = createNotifications(engine.db);
  const reminders = createReminders({ db: engine.db, ...(demo ? { notify: async () => {}, clock: () => new Date(Date.now() + skew) }
    : { notify: (title, body, topicIds) => notifications.fallback("reminder", { topicIds, title, body }) }) });
  // the apps read the ticket back with the feed, every 30 s
  setInterval(() => reminders.tick().catch(() => {}), 60_000).unref();
  // A demo trigger: a scripted change to the world (a PR's CI going red, a merge, a Notion status…), played when the
  // demo app asks for it.
  const triggers = demo ? { trigger: async (name) => {
    const steps = scripted.script.triggers?.[name];
    if (!steps) throw Object.assign(new Error(`no trigger ${name}`), { status: 404 });
    for (const s of steps) {
      if (s.wait) await new Promise((r) => setTimeout(r, s.wait));
      if (s.gh) await world.github(s.gh);
      if (s.notion) demo.notionChange(engine.db, s.notion, { recordTopic, syncTopicStatus });
      if (s.jumpTo) { skew = Math.max(skew, Date.parse(s.jumpTo) - Date.now()); await reminders.tick(); }
    }
  } } : null;
  api = createApi(engine, { token, summaries, usage: demo ? demo.demoUsage(scripted.script) : createUsage(),
    tickets: demo ? null : await createTickets(engine.db, fake ? { notion: fake } : {}), reminders, demo: triggers, notifications,
    settings: { get: () => readSettings(engine.db), put: (v) => saveSettings(engine.db, v) },
    phone: demo || fake || process.env.NOTION_INBOX_DB ? null : await phoneControl(engine) });
  // PR status from GitHub every 5 minutes, first pass now. ENGINE_PRS=0 turns it off (test engines). In demo mode,
  // GitHub is the script's: read on each scripted change, never on a timer.
  if (process.env.ENGINE_PRS !== "0" || demo) {
    const { createPrWatch, rereview } = await import("./prs.mjs");
    // A card is a nicety: one that fails to be made is left out.
    const prs = createPrWatch({ db: engine.db, ...(demo ? { read: world.read } : {}), onMerged: (pr) => engine.mergedCard(pr).catch(() => {}),
      onOpened: (pr) => engine.prOpened(pr).catch(() => {}),
      onRed: (pr) => { try { engine.ciRed(pr); } catch { /* the ticket still waits in T'attend */ } },
      // Agents end their turn after a push: these wake them (a failure leaves the ticket in T'attend, as a red one). Not
      // in demo mode: a scripted agent would play its next turn on a message its script does not expect.
      ...(demo ? {} : {
        onGreen: (pr) => { try { engine.ciGreen(pr); } catch { /* idem */ } },
        onFeedback: (pr) => { try { engine.prFeedback(pr); } catch { /* idem */ } },
        onPushed: (pr) => rereview(pr, readSettings(engine.db)["github.rereview"]),
      }) });
    const pass = () => prs.tick().catch(() => {});
    if (demo) world.bind(prs);
    else {
      pass();
      setInterval(pass, 5 * 60_000).unref();
      // Every minute, only the PRs an agent waits on (checks running, or pushed to since the last read).
      setInterval(() => prs.tick({ hot: true }).catch(() => {}), 60_000).unref();
    }
  }
  api.server.listen(port, "127.0.0.1", () => {
    // ENGINE_CONFIG: another file, for a second engine on a test inbox next to the real one.
    const file = process.env.ENGINE_CONFIG ?? join(homedir(), ".notion-inbox", "engine.json");
    mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
    writeFileSync(file, JSON.stringify({ port, token, pid: process.pid }), { mode: 0o600 });
    console.log(`engine on 127.0.0.1:${port}`);
    // The turns a restart cut short go on by themselves, now that the apps can follow them.
    if (!demo) engine.resumeCut();
    // Finished tickets' disk, freed 30 days on (cleanup.mjs): now, then once a day. Said in the engine's log. Only the
    // real engine on the real inbox: a test one (another inbox, fake Notion) shares the worktrees and its ticket ids.
    if (!demo && !fake && !process.env.NOTION_INBOX_DB) {
      const sweep = () => import("./cleanup.mjs").then(({ cleanup }) => cleanup(engine.db)).then((r) => {
        for (const c of r.cleaned) console.log(`cleanup #${c.topic_id}: ${c.removed.join(", ")}`);
        for (const k of r.skipped) console.log(`cleanup #${k.topic_id} kept (${k.reason}): ${k.path}`);
      }).catch((e) => console.error(`cleanup: ${e.message}`));
      sweep();
      setInterval(sweep, 24 * 3600_000).unref();
    }
  });
};

// A ticket made from the IDE: in one of the watched databases, assigned to the user, in the inbox at once (new.mjs).
// The bases' names are read once from Notion.
export const createTickets = async (db, { notion = null, ids = null, userId = process.env.NOTION_USER_ID } = {}) => {
  const [{ databases, create }, n] = await Promise.all([import("../new.mjs"), import("../notion.mjs")]);
  n.loadEnv();
  let known = null;
  const client = () => (notion ??= n.createNotion());
  const bases = async () => (known ??= await databases({ notion: client(), ids: ids ?? n.watchedDbs() }));
  return {
    bases,
    create: async ({ base, title }) => {
      if (!title?.trim()) throw Object.assign(new Error("Titre vide."), { status: 400 });
      if (!(await bases()).some((b) => b.id === base)) throw Object.assign(new Error("Base inconnue."), { status: 400 });
      const r = await create({ db, notion: client(), dbId: base, title, userId: userId ?? process.env.NOTION_USER_ID });
      return { topic_id: r.id, title: r.title, existed: !!r.existed };
    },
  };
};

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
