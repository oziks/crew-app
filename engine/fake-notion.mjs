// A Notion stand-in for test engines (ENGINE_NOTION_FAKE=1) and tests: never a call to the real API. Its databases come
// from the table below, its pages from the inbox's own snapshots; writes are kept in memory and logged.
const STATUS = (names) => names.map(([name, group], i) => ({ id: `o${i}`, name, group }));

export const FAKE_DATABASES = [
  { id: "fakebugs", title: "Bugs", options: STATUS([["Not started", "To-do"], ["Backlog", "To-do"], ["Ongoing", "In progress"], ["Code review", "In progress"],
    ["Fixed next deploy", "Complete"], ["Success", "Complete"], ["Rotten", "Complete"]]) },
  { id: "fakestories", title: "Stories", options: STATUS([["Next", "To-do"], ["Ready", "To-do"], ["Coding", "In progress"], ["In review", "In progress"],
    ["Released next deploy", "Complete"], ["Released in beta", "Complete"], ["Will not do", "Complete"]]) },
  { id: "fakeextension", title: "Extension", options: STATUS([["Idea", "To-do"], ["Not checked", "To-do"], ["In progress", "In progress"], ["Blocked", "In progress"],
    ["Fixed next extension deploy", "Complete"], ["Solved", "Complete"]]) },
];

const schemaOf = (d) => {
  const groups = ["To-do", "In progress", "Complete"].map((g) => ({ name: g, option_ids: d.options.filter((o) => o.group === g).map((o) => o.id) }));
  return {
    id: d.id, title: [{ plain_text: d.title }],
    properties: { Name: { type: "title" }, Status: { type: "status", status: { options: d.options.map(({ id, name }) => ({ id, name })), groups } } },
  };
};

// pages: page id → database id, for tests; otherwise a page goes to the database that has its snapshot's status.
export const createFakeNotion = ({ db = null, databases = FAKE_DATABASES, pages = {}, log = (line) => process.stderr.write(`${line}\n`), fail = null } = {}) => {
  const writes = [];
  const set = new Map(); // page id → status written
  const people = new Map(); // page id → Dev written
  const snapDev = (id) => {
    const row = db?.prepare("SELECT snapshot FROM pages WHERE id = ?").get(id);
    return row ? JSON.parse(row.snapshot).Dev?.value ?? [] : [];
  };
  const snapStatus = (id) => {
    const row = db?.prepare("SELECT snapshot FROM pages WHERE id = ?").get(id);
    const snap = row ? JSON.parse(row.snapshot) : {};
    return Object.entries(snap).find(([name, p]) => /^(status|lifecycle)$/i.test(name) && typeof p.value === "string")?.[1].value ?? null;
  };
  const dbOf = (id) => {
    if (pages[id]) return databases.find((d) => d.id === pages[id]) ?? databases[0];
    const status = set.get(id) ?? snapStatus(id);
    return databases.find((d) => d.options.some((o) => o.name === status)) ?? databases[[...id].reduce((n, c) => n + c.charCodeAt(0), 0) % databases.length];
  };
  const client = async (path, body, method = body ? "POST" : "GET") => {
    if (fail) throw new Error(fail);
    const [kind, id, rest] = path.split("?")[0].split("/");
    if (kind === "databases" && id && !rest && method === "GET") {
      return schemaOf(databases.find((d) => d.id === id) ?? { ...databases[0], id, title: `Base ${id.slice(0, 6)}` });
    }
    if (kind === "databases" && rest === "query") return { results: [], has_more: false };
    if (kind === "pages" && id && method === "GET") {
      const d = dbOf(id);
      const status = set.get(id) ?? snapStatus(id);
      return { id, url: `https://www.notion.so/${id}`, parent: { type: "database_id", database_id: d.id }, properties: {
        Name: { type: "title", title: [{ plain_text: `Ticket ${id.slice(0, 6)}` }] },
        Status: { type: "status", status: status ? { name: status } : null },
        Dev: { type: "people", people: (people.get(id) ?? snapDev(id)).map((u) => ({ id: u })) },
      } };
    }
    if (kind === "pages" && id && method === "PATCH") {
      writes.push({ path, body });
      log(`[fake notion] PATCH ${path} ${JSON.stringify(body)}`);
      const p = Object.values(body?.properties ?? {})[0];
      const name = p?.status?.name ?? p?.select?.name;
      if (name) set.set(id, name);
      if (p?.people) people.set(id, p.people.map((u) => u.id));
      return { id };
    }
    if (kind === "blocks") return { results: [], has_more: false };
    if (kind === "comments") return { results: [], has_more: false };
    if (kind === "users") return { name: "Fake" };
    throw new Error(`fake notion: ${method} ${path} not supported`);
  };
  return Object.assign(client, { writes });
};
