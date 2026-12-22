// Crew on the phone: pair with the code Crew shows, then what waits on the user, each request with its context, and the
// fleet at work. Read every 3 seconds while the app is in front. Cards are applied in Crew only.
"use strict";

const main = document.getElementById("main");
const state = document.getElementById("state");
const KEY = "crew.token";
let token = localStorage.getItem(KEY);
let feed = null;
let busy = new Set(); // requests being answered
let picks = {}; // request id -> { question -> Set(labels) }
let opened = new Set(); // contexts unfolded
let rendered = false;

if ("serviceWorker" in navigator) {
  navigator.serviceWorker.register("/sw.js").catch(() => {});
  // A tapped notification, the app already open: go to its request.
  navigator.serviceWorker.addEventListener("message", (e) => { if (e.data && e.data.open) { location.hash = e.data.open.split("#")[1] || ""; focusAsked(); } });
}

// MARK: notifications

const standalone = () => window.navigator.standalone || matchMedia("(display-mode: standalone)").matches;
let push = { supported: "PushManager" in window && "Notification" in window, on: false, busy: false, error: null };
const keyBytes = (b64) => {
  const s = atob(b64.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((b64.length + 3) % 4));
  return Uint8Array.from(s, (c) => c.charCodeAt(0));
};
const readPush = async () => {
  if (!push.supported || !token) return;
  try {
    const reg = await navigator.serviceWorker.ready;
    const sub = await reg.pushManager.getSubscription();
    const server = await api("/api/push");
    push.on = Boolean(sub) && server.on && Notification.permission === "granted";
  } catch { /* shown as off */ }
  render();
};
const enablePush = async () => {
  push.busy = true; push.error = null; render();
  try {
    if (await Notification.requestPermission() !== "granted") throw new Error("Notifications refusées : Réglages iPhone › Notifications › Crew.");
    const reg = await navigator.serviceWorker.ready;
    const { key } = await api("/api/push");
    const sub = (await reg.pushManager.getSubscription()) || await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(key) });
    await api("/api/push", { method: "PUT", body: JSON.stringify({ subscription: sub.toJSON() }) });
    push.on = true;
  } catch (e) { push.error = e.message; } finally { push.busy = false; render(); }
};
const pushBar = () => {
  if (!push.supported || push.on) return null;
  if (!standalone()) return el("div", { class: "note" }, "Pour les notifications, ouvre Crew depuis l'écran d'accueil.");
  return el("div", { class: "note" },
    el("span", {}, "Reçois une notification quand un agent t'attend."),
    el("button", { class: "btn go small", disabled: push.busy, onclick: enablePush }, "Activer"),
    push.error ? el("div", { class: "err" }, push.error) : null);
};

// The notifications and the icon's badge follow what still waits: an answered request's notification goes away.
const syncSystem = async (requests) => {
  const open = new Set(requests.map((r) => `${r.agent_id}:${r.request_id}`));
  if (navigator.setAppBadge) (requests.length ? navigator.setAppBadge(requests.length) : navigator.clearAppBadge()).catch(() => {});
  try {
    const reg = await navigator.serviceWorker.ready;
    for (const n of await reg.getNotifications()) if (!open.has(n.tag)) n.close();
  } catch { /* none to clear */ }
};

// The request a notification opened, brought into view.
const focusAsked = () => requestAnimationFrame(() => {
  const id = decodeURIComponent(location.hash.slice(1));
  const card = id && document.querySelector(`[data-ask="${CSS.escape(id)}"]`);
  if (card) { card.scrollIntoView({ block: "start", behavior: "smooth" }); card.classList.add("asked"); }
});

const el = (tag, attrs = {}, ...kids) => {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === "class") n.className = v;
    else if (k.startsWith("on")) n.addEventListener(k.slice(2), v);
    else if (v !== false && v != null) n.setAttribute(k, v === true ? "" : v);
  }
  for (const k of kids.flat()) if (k != null && k !== false) n.append(k.nodeType ? k : String(k));
  return n;
};

const api = async (path, opts = {}) => {
  const r = await fetch(path, { ...opts, headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) } });
  const body = await r.json().catch(() => ({}));
  if (r.status === 401 && token) { localStorage.removeItem(KEY); token = null; render(); }
  if (!r.ok) throw new Error(body.error || `Erreur ${r.status}`);
  return body;
};

// MARK: pairing

const pairing = () => {
  const err = el("div", { class: "err" });
  const input = el("input", { inputmode: "text", autocomplete: "one-time-code", maxlength: "6", placeholder: "······", autocapitalize: "characters" });
  const go = el("button", { class: "btn go", onclick: async () => {
    go.disabled = true; err.textContent = "";
    try {
      const r = await api("/api/pair", { method: "POST", body: JSON.stringify({ code: input.value, name: /iPhone/.test(navigator.userAgent) ? "iPhone" : "Téléphone" }) });
      token = r.token; localStorage.setItem(KEY, token); tick(); readPush();
    } catch (e) { err.textContent = e.message; go.disabled = false; }
  } }, "Appairer");
  return el("div", { class: "pair" },
    el("p", {}, "Entre le code affiché dans Crew, Réglages › Téléphone."),
    input, err, el("div", { class: "actions" }, go),
    standalone() ? null : el("p", { class: "hint" }, "Sur iPhone, ajoute d'abord Crew à l'écran d'accueil (Partager › Sur l'écran d'accueil) et appaire depuis l'app : Safari et l'app ne partagent pas leur appairage."));
};

// MARK: what waits

const activity = (a) => {
  if (!a) return null;
  if (a.state === "writing") return "Écrit…";
  if (a.state !== "tool") return "Réfléchit…";
  const t = a.tool ?? "";
  if (t === "Task" || t === "Agent") return "Lance un sous-agent…";
  if (t === "Bash") return "Exécute une commande…";
  if (/^(Edit|MultiEdit|Write|NotebookEdit)$/.test(t)) return "Modifie le code…";
  if (/^(Read|Grep|Glob)$/.test(t)) return "Lit le code…";
  return `Utilise ${t}…`;
};

const KINDS = { fix: "Fix", analyse: "Analyse", assistant: "Assistant", pilot: "Pilote", verify: "Vérification", build: "Outil" };
const kind = (x) => x.label || KINDS[x.kind] || "Agent";
const name = (x) => x.title ? `#${x.topic_id} ${x.title}` : (x.label || `Agent ${x.agent_id}`);

const answer = async (r, allow, extra = {}) => {
  busy.add(r.request_id); render();
  try {
    await api(`/api/agents/${r.agent_id}/answers/${encodeURIComponent(r.request_id)}`, { method: "POST", body: JSON.stringify({ allow, ...extra }) });
    await tick();
  } catch (e) { alertLine(e.message); } finally { busy.delete(r.request_id); render(); }
};

let problem = null;
const alertLine = (m) => { problem = m; render(); setTimeout(() => { problem = null; render(); }, 5000); };

// What the request would do, shown as it is: the command, the plan, the questions, or the tool's input.
const what = (r) => {
  const i = r.input || {};
  if (r.tool === "Bash") return el("div", { class: "what" }, i.command ?? "");
  if (r.tool === "ExitPlanMode") return el("div", { class: "what plan" }, i.plan ?? "");
  if (r.tool === "AskUserQuestion") return null;
  const shown = i.file_path ? `${i.file_path}\n\n${i.new_string ?? i.content ?? ""}` : JSON.stringify(i, null, 2);
  return el("div", { class: "what" }, el("div", { style: "color:var(--faint);margin-bottom:6px" }, r.tool), shown);
};

const questions = (r) => {
  const qs = (r.input && r.input.questions) || [];
  const mine = (picks[r.request_id] ??= {});
  const done = qs.every((q) => (mine[q.question]?.size ?? 0) > 0);
  return [
    ...qs.map((q) => el("div", { class: "q" }, el("p", {}, q.question),
      (q.options || []).map((o) => {
        const on = mine[q.question]?.has(o.label);
        return el("button", { class: `opt${on ? " on" : ""}`, onclick: () => {
          const s = (mine[q.question] ??= new Set());
          if (q.multiSelect) { if (s.has(o.label)) s.delete(o.label); else s.add(o.label); } else { s.clear(); s.add(o.label); }
          render();
        } }, o.label, o.description ? el("small", {}, o.description) : null);
      }))),
    el("div", { class: "actions" },
      el("button", { class: "btn go", disabled: !done || busy.has(r.request_id), onclick: () => {
        const answers = Object.fromEntries(qs.map((q) => [q.question, [...(mine[q.question] ?? [])].join(", ")]));
        answer(r, true, { input: { ...r.input, answers } });
      } }, "Répondre")),
  ];
};

const request = (r) => {
  const ctx = (r.context || []).join("\n\n").trim();
  const open = opened.has(r.request_id);
  const asks = r.tool === "AskUserQuestion";
  const plan = r.tool === "ExitPlanMode";
  return el("div", { class: "card wait", "data-ask": `${r.agent_id}:${r.request_id}` },
    el("div", { class: "who" }, el("span", { class: "dot wait" }), kind(r)),
    el("div", { class: "title" }, name(r)),
    r.reason ? el("div", { class: "reason" }, r.reason) : null,
    what(r),
    ctx ? el("div", { class: `ctx${open ? "" : " cut"}` }, ctx) : null,
    ctx && ctx.length > 280 ? el("button", { class: "more", onclick: () => { open ? opened.delete(r.request_id) : opened.add(r.request_id); render(); } }, open ? "Moins" : "Lire tout") : null,
    asks ? questions(r) : el("div", { class: "actions" },
      el("button", { class: "btn no", disabled: busy.has(r.request_id), onclick: () => {
        const why = prompt(plan ? "Ce qu'il faut changer au plan (facultatif)" : "Pourquoi (facultatif)");
        if (why === null) return;
        answer(r, false, why ? { message: why } : {});
      } }, plan ? "Refuser" : "Refuser"),
      el("button", { class: "btn go", disabled: busy.has(r.request_id), onclick: () => answer(r, true) }, plan ? "Approuver" : "Autoriser")));
};

const render = () => {
  main.replaceChildren();
  if (!token) { state.textContent = ""; return main.append(pairing()); }
  if (problem) main.append(el("div", { class: "err", style: "margin-top:12px" }, problem));
  if (!feed) return main.append(el("div", { class: "empty", style: "margin-top:20px" }, "Connexion au Mac…"));
  const { requests, cards, fleet } = feed;
  const bar = pushBar();
  if (bar) main.append(bar);
  main.append(el("h2", {}, "T'attend", el("span", { class: "n" }, requests.length || "")));
  if (!requests.length) main.append(el("div", { class: "empty" }, "Rien ne t'attend."));
  requests.forEach((r) => main.append(request(r)));
  if (cards.length) {
    main.append(el("h2", {}, "Cartes à appliquer dans Crew", el("span", { class: "n" }, cards.length)));
    cards.forEach((c) => main.append(el("div", { class: "row" }, el("span", { class: "t" }, `${name(c)} · ${c.reason || c.actions.map((a) => a.op).join(", ")}`))));
  }
  main.append(el("h2", {}, "Au travail", el("span", { class: "n" }, fleet.length || "")));
  if (!fleet.length) main.append(el("div", { class: "empty" }, "Aucun agent ne travaille."));
  fleet.forEach((a) => main.append(el("div", { class: "row" },
    el("span", { class: `dot ${a.status === "working" || a.status === "preparing" ? "work" : "wait"}` }),
    el("span", { class: "t" }, name(a)),
    el("span", { class: "s" }, activity(a.activity) || (a.status === "preparing" ? "Prépare…" : "")))));
};

const tick = async () => {
  if (!token || document.hidden) return;
  try {
    feed = await api("/api/feed");
    state.textContent = feed.requests.length ? `${feed.requests.length} t'attend` : "à jour";
    state.className = "";
    syncSystem(feed.requests);
    const first = !rendered; rendered = true;
    render();
    if (first) focusAsked();
    return;
  } catch (e) {
    if (!token) return;
    state.textContent = "Mac injoignable"; state.className = "off";
  }
  render();
};

render();
tick();
readPush();
setInterval(tick, 3000);
window.addEventListener("hashchange", focusAsked);
document.addEventListener("visibilitychange", tick);
