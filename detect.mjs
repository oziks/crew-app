import { ui } from "./engine/texts.mjs";

const STATUS_NAME = /status|lifecycle/i;

const propValue = (p) => {
  if (!p) return null;
  if (p.type === "people") return (p.people ?? []).map((u) => u.id);
  if (p.type === "status") return p.status?.name ?? null;
  if (p.type === "select") return p.select?.name ?? null;
  if (p.type === "relation") return (p.relation ?? []).map((r) => r.id);
  return undefined;
};

// The ticket's parent page id, from its parent relation ("élément parent", "Parent item"…), or null.
export const parentOf = (snap) =>
  Object.entries(snap ?? {}).find(([name, p]) => p.type === "relation" && /parent/i.test(name) && p.value.length)?.[1].value[0] ?? null;

export const snapshot = (page) => {
  const props = {};
  for (const [name, p] of Object.entries(page.properties ?? {})) {
    const v = propValue(p);
    if (v !== undefined) props[name] = { type: p.type, value: v };
  }
  return props;
};

export const title = (page) => {
  const t = Object.values(page.properties ?? {}).find((p) => p.type === "title");
  return t?.title?.map((r) => r.plain_text).join("") || "(sans titre)";
};

const mentions = (comment, userId) =>
  (comment.rich_text ?? []).some((r) => r.type === "mention" && r.mention?.user?.id === userId);

const inSquad = (page, squad) =>
  Boolean(squad) &&
  Object.entries(page.properties ?? {}).some(([name, p]) => {
    if (!/^squad$/i.test(name)) return false;
    if (p.type === "multi_select") return p.multi_select.some((o) => o.name === squad);
    if (p.type === "select") return p.select?.name === squad;
    return false;
  });

// prev: snapshot from last poll (undefined = page never seen). Returns events about the user.
export const detect = ({ page, prev, comments = [], userId, watchedDbs = [], since, squad }) => {
  const events = [];
  const cur = snapshot(page);
  const dbId = page.parent?.database_id?.replaceAll("-", "");
  const watched = watchedDbs.length === 0 || watchedDbs.includes(dbId);
  const mine = Object.values(cur).some((p) => p.type === "people" && p.value.includes(userId));
  // The user (or an agent acting with their Notion account) made the last edit: they already know about it.
  const byMe = page.last_edited_by?.id === userId;
  // Who made the change, for the inbox's « Dernière action »: Notion's last editor for a property, the author for a comment.
  const editor = page.last_edited_by?.id ?? null;

  if (!prev) {
    if (watched && inSquad(page, squad) && since && page.created_time > since && page.created_by?.id !== userId && !mine) {
      events.push({ kind: "new_ticket", by: page.created_by?.id ?? null, detail: ui(`Nouveau ticket ${squad}, pas assigné à toi`, `New ${squad} ticket, not assigned to you`) });
    }
    if (mine && page.created_by?.id !== userId) events.push({ kind: "assigned", by: page.created_by?.id ?? null, detail: ui("Assigné à toi", "Assigned to you") });
    // A ticket the user created (or an agent created for them) and is on: into the queue, read, no notification.
    if (mine && watched && page.created_by?.id === userId) {
      const on = Object.entries(cur).filter(([, p]) => p.type === "people" && p.value.includes(userId)).map(([name]) => name);
      events.push({ kind: "assigned", detail: ui(`Créé par toi, tu es dessus (${on.join(", ")})`, `Created by you, you are on it (${on.join(", ")})`), silent: true });
    }
  } else {
    for (const [name, p] of Object.entries(cur)) {
      const before = prev[name]?.value;
      if (p.type === "people" && p.value.includes(userId) && !(before ?? []).includes(userId)) {
        events.push(byMe ? { kind: "assigned", detail: ui(`Tu t'es mis dessus (${name})`, `You put yourself on it (${name})`), silent: true }
          : { kind: "assigned", by: editor, detail: ui(`Assigné à toi (${name})`, `Assigned to you (${name})`) });
      }
      if (mine && !byMe && p.type !== "people" && STATUS_NAME.test(name) && before !== undefined && before !== p.value) {
        const empty = ui("vide", "empty");
        events.push({ kind: "status", by: editor, detail: ui(`Statut de ton ticket, ${name} : ${before ?? empty} → ${p.value ?? empty}`, `Status of your ticket, ${name}: ${before ?? empty} → ${p.value ?? empty}`), to: p.value ?? null });
      }
    }
  }

  for (const c of comments) {
    if (c.created_by?.id === userId) continue;
    const text = (c.rich_text ?? []).map((r) => r.plain_text).join("").slice(0, 300);
    const by = c.created_by?.id ?? null;
    if (mentions(c, userId)) events.push({ kind: "mention", by, detail: ui(`Tu es mentionné : ${text}`, `You are mentioned: ${text}`) });
    else if (mine) events.push({ kind: "comment", by, detail: ui(`Commentaire sur ton ticket : ${text}`, `Comment on your ticket: ${text}`) });
  }
  return { events, snapshot: cur, mine };
};

const MAIN_STATUS = /^(status|lifecycle)$/i;
const CLOSED = /released|next deploy|to verify|success|delivered|abandoned|failed|rotten|archived|solved|will not do|already reported|for future|terminé|done|finished/i;

export const isClosed = (page) =>
  Object.entries(snapshot(page)).some(([name, p]) => MAIN_STATUS.test(name) && typeof p.value === "string" && CLOSED.test(p.value));

// An event that only says the ticket moved on (next deploy, to verify, closed): nothing new for a ticket the user closed.
export const isProgress = (e) => e.kind === "status" && typeof e.to === "string" && CLOSED.test(e.to);

// The ticket's Status (else Lifecycle) from a snapshot, without its leading emoji, and whether it is a closing value.
export const notionStatus = (snap) => {
  const value = Object.entries(snap ?? {}).find(([name, p]) => MAIN_STATUS.test(name) && typeof p.value === "string" && p.value)?.[1].value;
  if (!value) return { status: null, closed: false };
  return { status: value.replace(/^[^\p{L}\p{N}]+/u, "").trim(), closed: CLOSED.test(value) };
};

// Events for what existed before the inbox started: open tickets the user is on, and recent mentions of them.
export const backfillEvents = ({ page, comments = [], userId, since }) => {
  const events = [];
  const cur = snapshot(page);
  const on = Object.entries(cur).filter(([, p]) => p.type === "people" && p.value.includes(userId)).map(([name]) => name);
  if (on.length && !isClosed(page)) {
    const status = Object.entries(cur).filter(([name, p]) => MAIN_STATUS.test(name) && p.value).map(([name, p]) => `${name}${ui(" : ", ": ")}${p.value}`);
    const more = status.length ? `, ${status.join(", ")}` : "";
    events.push({ kind: "assigned", detail: ui(`Historique, tu es sur ce ticket (${on.join(", ")})${more}`, `History, you are on this ticket (${on.join(", ")})${more}`) });
  }
  for (const c of comments) {
    if (c.created_by?.id === userId || c.created_time < since || !mentions(c, userId)) continue;
    const text = (c.rich_text ?? []).map((r) => r.plain_text).join("").slice(0, 300);
    events.push({ kind: "mention", detail: ui(`Historique, tu es mentionné le ${c.created_time.slice(0, 10)} : ${text}`, `History, you were mentioned on ${c.created_time.slice(0, 10)}: ${text}`) });
  }
  return events;
};
