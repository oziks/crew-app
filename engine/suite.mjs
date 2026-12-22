// The three lines a ticket agent ends a working turn with (SUMMARY_RULE), read as the app reads them (TurnSummary.parse):
// only the text's last three non-empty lines, "Fait", "En cours", "Suite" in that order; bold, list markers and accents
// optional. And whether its Suite is a step the agent says it will take itself, which Crew turns into a « Vas-y » card.

const fold = (s) => s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

// "**Fait** : x", "**Fait :** x", "- Fait: x", "> **En cours** - x"… → "x"; null when the line is not that label's.
const value = (line, name) => {
  const s = line.replace(/^[-*>•_ ]+/, "");
  if (!fold(s).startsWith(name)) return null;
  const rest = s.slice(name.length).replace(/^[*_  ]+/, "");
  if (!rest || !":—–-".includes(rest[0])) return null;
  const v = rest.slice(1).replaceAll("**", "").trim();
  const clean = /^[*_]/.test(v) ? v.replace(/^[*_]+/, "").trim() : v;
  return clean || null;
};

export const turnSummary = (text) => {
  const lines = String(text ?? "").split("\n");
  while (lines.length && !lines.at(-1).trim()) lines.pop();
  if (lines.length < 3) return null;
  const tail = lines.slice(-3).map((l) => l.trim());
  const values = ["fait", "en cours", "suite"].map((name, i) => value(tail[i], name));
  if (values.some((v) => v == null)) return null;
  return { body: lines.slice(0, -3).join("\n").trim(), done: values[0], running: values[1], next: values[2] };
};

// A step the agent takes itself ("je suis la PR", "j'ouvre la PR", "on relance la CI"); not one that waits on the user
// (« rien », a question, their review or go) nor on something else (« j'attends la CI »).
const SELF = /^(?:je |j['’]|on )/;
const WAITS = /^(?:je |j['’]|on )(?:t['’]|vous |l['’]|la |le |les )?attend/;
const HANDS_OFF = /\b(?:ta revue|ta relecture|ta review|ta validation|ta decision|ton go|ton avis|ton accord|ton feu vert|a toi)\b|^(?:je |on )(?:te|vous) laisse\b/;

export const selfStep = (next) => {
  const text = String(next ?? "").trim();
  const head = fold(text).replace(/^[\s«»"'“”‘’*_`]+/, "");
  if (!head || head.startsWith("rien") || text.endsWith("?")) return null;
  if (!SELF.test(head) || WAITS.test(head) || HANDS_OFF.test(head)) return null;
  return text;
};

// The Suite of a turn's last message when it is such a step, else null.
export const suiteStep = (text) => selfStep(turnSummary(text)?.next);
