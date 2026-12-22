// The model and effort each use of the engine runs with: one table of defaults, the user's overrides (Réglages, Modèles)
// kept in meta as "models.<use>.<model|effort>". A value that is not one of the lists below, or a use the user never set,
// runs with its default. Without this, every agent inherited the user settings' model and effort.

export const MODELS = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"];
export const EFFORTS = ["low", "medium", "high", "xhigh", "max"];

// Per use: the agent kinds (engine.mjs), the ticket summaries (summary.mjs) and the agents' sub-agents (subagents.mjs).
// In the order the settings show them.
export const DEFAULTS = {
  assistant: { model: "claude-opus-5-5", effort: "low" },
  fix: { model: "claude-opus-5-5", effort: "medium" },
  analyse: { model: "claude-opus-5-5", effort: "medium" },
  chat: { model: "claude-opus-5-5", effort: "medium" },
  pilot: { model: "claude-opus-5-5", effort: "medium" },
  tickets: { model: "claude-opus-5-5", effort: "low" },
  summary: { model: "claude-opus-5-5", effort: "low" },
  // The agents' sub-agents (subagents.mjs): low by default; the medium variant only when one answers NEEDS_MEDIUM.
  subagent: { model: "claude-opus-5-5", effort: "low" },
  subagent_medium: { model: "claude-opus-5-5", effort: "medium" },
};
export const USES = Object.keys(DEFAULTS);

const FIELDS = { model: MODELS, effort: EFFORTS };
const key = (use, field) => `models.${use}.${field}`;

// The user's own values for a use, the valid ones only: { model?, effort? }.
export const overrides = (db, use) => {
  const out = {};
  for (const [field, valid] of Object.entries(FIELDS)) {
    const v = db.prepare("SELECT v FROM meta WHERE k = ?").get(key(use, field))?.v;
    if (valid.includes(v)) out[field] = v;
  }
  return out;
};

// What a use runs with: { model, effort }, or null for a use the table does not know (it then inherits, as before).
export const choiceFor = (db, use) => (DEFAULTS[use] ? { ...DEFAULTS[use], ...overrides(db, use) } : null);

// The settings' rows: each use with its default, the user's values and what applies.
export const listModels = (db) => ({
  models: MODELS, efforts: EFFORTS,
  uses: USES.map((use) => ({ use, default: DEFAULTS[use], override: overrides(db, use), choice: choiceFor(db, use) })),
});

// The user sets a use's model or effort: a listed value, "" or null back to the default. Anything else is refused.
export const setModel = (db, use, values = {}) => {
  if (!DEFAULTS[use]) throw Object.assign(new Error(`unknown use ${use}`), { status: 404 });
  for (const [field, v] of Object.entries(values ?? {})) {
    const valid = FIELDS[field];
    if (!valid) throw Object.assign(new Error(`unknown field ${field}`), { status: 400 });
    if (v === "" || v == null || v === DEFAULTS[use][field]) db.prepare("DELETE FROM meta WHERE k = ?").run(key(use, field));
    else if (valid.includes(v)) db.prepare("INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(key(use, field), v);
    else throw Object.assign(new Error(`${field} ${v}: not one of ${valid.join(", ")}`), { status: 400 });
  }
  return listModels(db).uses.find((u) => u.use === use);
};
