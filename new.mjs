// Topics added by hand. A Notion URL adopts that page (N in the inbox pane); a title creates a ticket assigned to
// the user in one of the watched databases (N, or create_tickets from any Claude session, after the user approved the
// draft). Either way the topic opens read, in "À faire", and the page is seeded so the poller does not replay it.
// CLI: node new.mjs dbs | adopt URL | create DB_ID TITLE → prints "#<topic> <title>" (or the error on stderr).
import { notionStatus, snapshot, title as pageTitle } from "./detect.mjs";
import { recordTopic, seedPage, syncTopicStatus, topicOfPage } from "./notion.mjs";
import { ui } from "./engine/texts.mjs";

// The page id of a Notion URL (or a bare id): the peeked page (?p=) if any, else the path's last 32 hex characters.
export const pageIdFromUrl = (text) => {
  const peek = text.match(/[?&]p=([0-9a-f]{32})/i);
  if (peek) return peek[1].toLowerCase();
  const hex = text.trim().split(/[?#]/)[0].replaceAll("-", "").match(/[0-9a-f]{32}(?![0-9a-f])/gi);
  return hex ? hex.at(-1).toLowerCase() : null;
};

const addTopic = (db, page, comments, detail, now) => {
  seedPage(db, page, comments);
  // Already in the inbox: that topic, brought back to do when the user had closed it (adding it is their gesture).
  const known = topicOfPage(db, page.id);
  if (known) {
    if (["done", "ignored"].includes(known.state)) {
      db.prepare("UPDATE topics SET state = 'triaged', log = log || ?, updated_at = ? WHERE id = ?").run(`\n${now} manual: ${detail}`, now, known.id);
    }
    return { id: known.id, title: pageTitle(page), url: page.url, existed: true };
  }
  const id = recordTopic(db, { page, title: pageTitle(page), url: page.url, events: [{ kind: "manual", detail, silent: true }], now });
  syncTopicStatus(db, page.id, snapshot(page));
  return { id, title: pageTitle(page), url: page.url, existed: false };
};

export const adopt = async ({ db, notion, url, now = new Date().toISOString() }) => {
  const id = pageIdFromUrl(url);
  if (!id) throw new Error(ui("Pas une URL Notion.", "Not a Notion URL."));
  const page = await notion(`pages/${id}`);
  const { results: comments = [] } = await notion(`comments?block_id=${id}&page_size=100`);
  return addTopic(db, page, comments, ui("Ajouté à la main", "Added by hand"), now);
};

// A plain-text description as Notion blocks: "- " lines are bullets, "## " lines headings, blank lines split
// paragraphs. Notion caps a text run at 2000 characters and a page creation at 100 blocks.
export const toBlocks = (text = "") => {
  const rich = (t) => (t.match(/[\s\S]{1,2000}/g) ?? []).map((content) => ({ type: "text", text: { content } }));
  const block = (type, t) => ({ object: "block", type, [type]: { rich_text: rich(t) } });
  const out = [];
  let para = [];
  const flush = () => para.length && (out.push(block("paragraph", para.join("\n"))), (para = []));
  for (const line of text.split("\n")) {
    const bullet = line.match(/^\s*[-*•]\s+(.*)/);
    const heading = line.match(/^#{1,3}\s+(.*)/);
    if (!line.trim()) flush();
    else if (bullet) flush(), out.push(block("bulleted_list_item", bullet[1]));
    else if (heading) flush(), out.push(block("heading_3", heading[1]));
    else para.push(line);
  }
  flush();
  return out.slice(0, 100);
};

export const create = async ({ db, notion, dbId, title, description = "", userId, now = new Date().toISOString(), detail = ui("Créé depuis l'inbox", "Created from the inbox") }) => {
  const name = title.trim();
  if (!name) throw new Error(ui("Titre vide.", "Empty title."));
  const { properties } = await notion(`databases/${dbId}`);
  const titleProp = Object.keys(properties).find((k) => properties[k].type === "title");
  const props = { [titleProp]: { title: [{ text: { content: name } }] } };
  if (properties.Dev?.type === "people") props.Dev = { people: [{ id: userId }] };
  const children = toBlocks(description);
  const page = await notion("pages", { parent: { database_id: dbId }, properties: props, ...(children.length && { children }) });
  return addTopic(db, page, [], detail, now);
};

// A base given by id or by name (case and accents of the start ignored: "roadmap", "Feature feedback", "stories").
export const resolveBase = (bases, base) => {
  const key = String(base).trim().toLowerCase().replaceAll("-", "");
  const found =
    bases.find((b) => b.id === key) ??
    bases.find((b) => b.title.toLowerCase() === key) ??
    bases.find((b) => b.title.toLowerCase().includes(key));
  if (!found) throw new Error(`Unknown base "${base}": ${bases.map((b) => b.title).join(", ")}.`);
  return found;
};

// Open tickets of the base whose title shares the most words (4+ letters) with this one, two at least when the title
// has two: a hint against duplicates.
const words = (t) => [...new Set(t.toLowerCase().match(/[\p{L}\p{N}]{4,}/gu) ?? [])];
export const similar = async ({ db, notion, dbId, title }) => {
  const wanted = words(title).slice(0, 10);
  if (!wanted.length) return [];
  const { properties } = await notion(`databases/${dbId}`);
  const titleProp = Object.keys(properties).find((k) => properties[k].type === "title");
  const filter = { or: wanted.map((w) => ({ property: titleProp, title: { contains: w } })) };
  const { results } = await notion(`databases/${dbId}/query`, { filter, page_size: 100 });
  const topic = db.prepare("SELECT id FROM topics WHERE page_id = ?");
  return results
    .filter((p) => !p.archived && !p.in_trash && !notionStatus(snapshot(p)).closed)
    .map((p) => ({ p, score: words(pageTitle(p)).filter((w) => wanted.includes(w)).length }))
    .filter((x) => x.score >= Math.min(2, wanted.length))
    .sort((x, y) => y.score - x.score)
    .slice(0, 3)
    .map(({ p }) => ({ title: pageTitle(p), url: p.url, status: notionStatus(snapshot(p)).status, inbox_topic: topic.get(p.id)?.id ?? null }));
};

// Several tickets in one go; one failing does not stop the others, each result says how it went.
export const createMany = async ({ db, notion, bases, tickets, userId, now }) => {
  const results = [];
  for (const t of tickets) {
    try {
      const base = resolveBase(bases, t.base);
      const r = await create({ db, notion, dbId: base.id, title: t.title, description: t.description, userId, now, detail: ui("Créé depuis une conversation", "Created from a conversation") });
      results.push({ ok: true, base: base.title, topic: r.id, title: r.title, url: r.url });
    } catch (e) {
      results.push({ ok: false, title: t.title, error: e.message });
    }
  }
  return results;
};

export const databases = async ({ notion, ids }) =>
  Promise.all(ids.map(async (id) => ({ id, title: (await notion(`databases/${id}`)).title.map((t) => t.plain_text).join("") })));

if (import.meta.url === `file://${process.argv[1]}`) {
  const { createNotion, loadEnv, openDb, watchedDbs } = await import("./notion.mjs");
  loadEnv();
  const [cmd, a, ...rest] = process.argv.slice(2);
  const notion = createNotion();
  try {
    if (cmd === "dbs") {
      for (const d of await databases({ notion, ids: watchedDbs() })) console.log(`${d.id}\t${d.title}`);
    } else {
      const db = openDb();
      const r = cmd === "adopt"
        ? await adopt({ db, notion, url: a })
        : await create({ db, notion, dbId: a, title: rest.join(" "), userId: process.env.NOTION_USER_ID });
      console.log(`${r.existed ? ui("Déjà dans l'inbox : ", "Already in the inbox: ") : ""}#${r.id} ${r.title}`);
    }
  } catch (e) {
    console.error(e.message);
    process.exit(1);
  }
}
