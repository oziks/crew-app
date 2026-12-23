// A ticket's Notion status, moved along its work: "doing" when the user launches a fix (at once: the launch is their
// gesture), "review" when a PR opens and "next_deploy" once all its PRs are merged (cards they apply). Never backwards.
// Status names differ per database: each one's options are read from Notion (cached a day), a role is guessed from the
// names with the tables below, and the user's overrides (Réglages, Statuts Notion) win; a role set to none moves nothing.
// Crew's other Notion write lives here too: the user assigned to a ticket, from an assistant card they applied.
import { adopt } from "../new.mjs";
import { assignPage, setPageStatus } from "../notion.mjs";
import { ui } from "./texts.mjs";

export const ROLES = ["doing", "review", "next_deploy"];

// The names a role is guessed from, most specific first: the first pattern an option matches, in this order, wins.
// Matched on the name lowercased, its leading emoji dropped.
export const ROLE_NAMES = {
  doing: [/^coding$/, /^in progress$/, /^ongoing$/, /^doing$/, /^en cours$/, /\bin dev\b|\bdevelopment\b/, /\bwip\b/],
  // Not "To verify": in some bases it is the check once deployed (staging, then prod), never a PR's review.
  review: [/^code review$/, /^in review$/, /review/],
  next_deploy: [/^fixed next deploy$/, /^released next deploy$/, /^next deploy$/, /next .*deploy/, /ready (to|for) (deploy|release)|\bto deploy\b/],
};

// Where a status stands, for "never backwards": the first stage whose pattern matches, else its Notion group
// (To-do, In progress, Complete), else before the work.
const STAGES = [
  ["next_deploy", [...ROLE_NAMES.next_deploy, /^to (verify|validate)$/, /\bqa\b|\btesting\b/]], // checked once deployed
  ["closed", [/\b(done|success|solved|rotten|will not do|won.?t do|wontfix|abandoned|archived|cancell?ed|duplicate|delivered|terminé|finished|closed|failed|already reported|for future|released|shipped|in prod)\b/]],
  ["review", ROLE_NAMES.review],
  ["doing", ROLE_NAMES.doing],
  ["held", [/\b(blocked|on hold|paused|waiting)\b/]], // under way, but never a status Crew moves to
];
const RANK = { before: 0, doing: 1, held: 1, review: 2, next_deploy: 3, closed: 4 };
const GROUP = { "to-do": "before", "to do": "before", "in progress": "doing", complete: "closed" };

export const clean = (name) => String(name ?? "").replace(/^[^\p{L}\p{N}]+/u, "").trim().toLowerCase();

export const stage = (name, group = null) => {
  const n = clean(name);
  if (!n) return "before";
  const hit = STAGES.find(([, patterns]) => patterns.some((p) => p.test(n)));
  return hit?.[0] ?? GROUP[clean(group)] ?? "before";
};

// options: [{ name, group }] → { doing, review, next_deploy }, each an option's exact name or null.
export const guessRoles = (options) => Object.fromEntries(ROLES.map((role) => {
  for (const p of ROLE_NAMES[role]) {
    const hit = options.find((o) => p.test(clean(o.name)));
    if (hit) return [role, hit.name];
  }
  return [role, null];
}));

// The user's override per role: an option's name, "" for none; a role they did not set, or set to a name the database no
// longer has, keeps its guess.
export const effectiveRoles = (options, override = {}) => {
  const guess = guessRoles(options);
  const names = new Set(options.map((o) => o.name));
  return Object.fromEntries(ROLES.map((r) => {
    const o = override?.[r];
    if (o === "") return [r, null];
    return [r, o != null && names.has(o) ? o : guess[r]];
  }));
};

// A status's rank: its role when it is one, else its stage.
export const rankOf = (name, { options = [], roles = {} } = {}) => {
  if (!name) return 0;
  for (const r of [...ROLES].reverse()) if (roles[r] === name) return RANK[r];
  return RANK[stage(name, options.find((o) => o.name === name)?.group)];
};

// Moving to role's status goes forward from current: never the same rank, never back.
export const forward = (current, role, schema) => RANK[role] > rankOf(current, schema);

// A database's schema → its status property: the candidate (a status, or a select named Status, Statut or Lifecycle)
// whose options carry the most roles, the dev's workflow; on a tie, one named Lifecycle, then Status, a status before a
// select. A base can hold the dev's and the product's lifecycle side by side: Stories' dev status is Lifecycle (its
// Status select is unused), Feature feedback's is Status (its Lifecycle select is the product's).
export const parseSchema = (id, j) => {
  const title = (j.title ?? []).map((t) => t.plain_text).join("") || id;
  const props = Object.entries(j.properties ?? {});
  const main = (name) => (/^lifecycle$/i.test(name) ? 0 : /^status$/i.test(name) ? 1 : 2);
  const covered = (p) => Object.values(guessRoles((p[p.type]?.options ?? []).map((o) => ({ name: o.name })))).filter(Boolean).length;
  const status = props.filter(([name, p]) => p.type === "status" || (p.type === "select" && /status|statut|lifecycle/i.test(name)))
    .map(([name, p]) => [name, p, covered(p)])
    .sort(([a, x, ca], [b, y, cb]) => cb - ca || main(a) - main(b) || (x.type === "status" ? 0 : 1) - (y.type === "status" ? 0 : 1))[0];
  if (!status) return { id, title, prop: null, type: null, options: [] };
  const [prop, p] = status;
  const groups = p.status?.groups ?? [];
  const options = (p[p.type]?.options ?? []).map((o) => ({ name: o.name, group: groups.find((g) => (g.option_ids ?? []).includes(o.id))?.name ?? null }));
  return { id, title, prop, type: p.type, options };
};

// Notion's refusals, said as what the user can do about them: the inbox's integration, not their account, reads and writes.
export const accessError = (message) => {
  const m = String(message ?? "");
  if (/: 403 .*restricted_resource/.test(m)) return ui("l'intégration Notion de l'inbox ne peut pas modifier cette page : coche « Update content » dans ses Capabilities (notion.so/profile/integrations)",
    "the inbox's Notion integration cannot edit this page: check “Update content” in its Capabilities (notion.so/profile/integrations)");
  if (/: 404 .*object_not_found/.test(m)) return ui("l'intégration Notion de l'inbox ne voit pas cette page : partage sa base avec elle (••• › Connections)",
    "the inbox's Notion integration cannot see this page: share its database with it (••• › Connections)");
  return m;
};

const noPage = () => ui("un pilote n'a pas de page Notion", "a pilot has no Notion page");

const DAY = 24 * 3600_000;
// Bumped when parseSchema's choice changes: a schema cached by an older one is read again.
const SCHEMA_VERSION = 2;
const bare = (id) => String(id ?? "").replaceAll("-", "");

// notion: the client (notion.mjs createNotion, a fake in tests and test engines). watched: the watched databases' ids,
// listed in the settings even before a ticket of theirs moved.
export const createStatuses = ({ db, notion, watched = () => [], now = () => Date.now() }) => {
  const meta = (k) => db.prepare("SELECT v FROM meta WHERE k = ?").get(k)?.v ?? null;
  const put = (k, v) => db.prepare("INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(k, v);

  // Cached a day; Notion unreachable, the last one read does.
  const schema = async (dbId, { force = false } = {}) => {
    const id = bare(dbId);
    const cached = JSON.parse(meta(`notion.db.${id}`) ?? "null");
    const fresh = cached?.v === SCHEMA_VERSION;
    if (fresh && !force && now() - cached.at < DAY) return cached;
    try {
      const s = { ...parseSchema(id, await notion(`databases/${id}`)), at: now(), v: SCHEMA_VERSION };
      put(`notion.db.${id}`, JSON.stringify(s));
      return s;
    } catch (e) {
      if (cached) return cached;
      throw e;
    }
  };

  const override = (id) => JSON.parse(meta(`notion.roles.${bare(id)}`) ?? "{}");
  const withRoles = (s) => ({ ...s, guess: guessRoles(s.options), override: override(s.id), roles: effectiveRoles(s.options, override(s.id)) });

  // The settings' list: the watched databases and every one a ticket's status was read from, with a status property.
  const databases = async () => {
    const ids = new Set([...watched().map(bare), ...db.prepare("SELECT k FROM meta WHERE k LIKE 'notion.db.%'").all().map((r) => r.k.slice(10))]);
    const out = [];
    for (const id of ids) {
      try {
        const s = await schema(id);
        if (s.prop && s.options.length) out.push(withRoles(s));
      } catch { /* no access to it: not listed */ }
    }
    return out.sort((a, b) => a.title.localeCompare(b.title));
  };

  const setRoles = async (dbId, roles) => {
    const s = await schema(dbId);
    const names = new Set(s.options.map((o) => o.name));
    const next = { ...override(s.id) };
    for (const r of ROLES) {
      if (!(r in (roles ?? {}))) continue;
      const v = roles[r];
      if (v == null) delete next[r]; // back to the guess
      else if (v === "" || names.has(v)) next[r] = v;
      else throw Object.assign(new Error(ui(`« ${v} » n'est pas un statut de ${s.title}`, `“${v}” is not a status of ${s.title}`)), { status: 400 });
    }
    put(`notion.roles.${s.id}`, JSON.stringify(next));
    return withRoles(s);
  };

  // The ticket as Notion has it now: its database, schema, roles and live status.
  const ticket = async (topicId) => {
    const t = db.prepare("SELECT page_id FROM topics WHERE id = ?").get(topicId);
    if (!t) throw Object.assign(new Error(`no topic ${topicId}`), { status: 404 });
    if (t.page_id.startsWith("pilot:")) throw Object.assign(new Error(noPage()), { status: 400 });
    const page = await notion(`pages/${t.page_id}`);
    const dbId = page.parent?.database_id;
    if (!dbId) throw new Error(ui("ce ticket n'est pas dans une base Notion", "this ticket is not in a Notion database"));
    const s = withRoles(await schema(dbId));
    if (!s.prop) throw new Error(ui(`${s.title} n'a pas de propriété statut`, `${s.title} has no status property`));
    const p = page.properties?.[s.prop];
    return { pageId: t.page_id, schema: s, current: p?.[p?.type]?.name ?? null };
  };

  // What moving to role would do: { move, target, current }, move false when the role is none or it would go back.
  const plan = async (topicId, role) => {
    const t = await ticket(topicId);
    const target = t.schema.roles[role];
    // unset: no status of the database was recognized for the role and the user did not set it to none, a gap they can fill
    // in Réglages › Statuts Notion rather than a silent no-op.
    const unset = !target && t.schema.override?.[role] !== "";
    return { move: Boolean(target) && target !== t.current && forward(t.current, role, t.schema), target, current: t.current, database: t.schema.title, prop: t.schema.prop, unset };
  };

  // The write: name must be one of the database's statuses; with a role, refused when Notion already went past it.
  const write = async (topicId, name, role = null) => {
    const t = await ticket(topicId);
    if (!t.schema.options.some((o) => o.name === name)) throw new Error(ui(`« ${name} » n'est pas un statut de ${t.schema.title}`, `“${name}” is not a status of ${t.schema.title}`));
    if (t.current === name) return { status: name, changed: false };
    if (role && ROLES.includes(role) && !forward(t.current, role, t.schema)) {
      throw new Error(ui(`déjà en « ${t.current} » dans Notion : statut laissé tel quel`, `already “${t.current}” in Notion: status left as is`));
    }
    await setPageStatus(db, notion, { pageId: t.pageId, prop: t.schema.prop, type: t.schema.type, name });
    return { status: name, changed: true, from: t.current };
  };

  // An assistant's assign card applied: the user put on the ticket, adopted first from its Notion link when the inbox does
  // not have it (url, topicId 0).
  const assign = async ({ topicId = 0, url = null, userId = process.env.NOTION_USER_ID }) => {
    try {
      const id = topicId || (await adopt({ db, notion, url })).id;
      const t = db.prepare("SELECT page_id, title FROM topics WHERE id = ?").get(id);
      if (!t) throw Object.assign(new Error(`no topic ${id}`), { status: 404 });
      if (t.page_id.startsWith("pilot:")) throw Object.assign(new Error(noPage()), { status: 400 });
      return { topic_id: id, title: t.title, ...(await assignPage(db, notion, { pageId: t.page_id, userId })) };
    } catch (e) {
      throw Object.assign(new Error(accessError(e.message)), { status: e.status });
    }
  };

  return { schema, databases, setRoles, ticket, plan, write, assign };
};
