// The three lines a ticket agent ends a working turn with (summaryRule), read as the app reads them (TurnSummary.parse):
// only the text's last three non-empty lines, "Done", "In progress", "Next" in that order, or the French "Fait", "En
// cours", "Suite", whatever the configured language (an agent may answer in either); bold, list markers and accents
// optional. And whether its Next is a step the agent says it will take itself, which Crew turns into a "Go ahead" card.

const fold = (s) => s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

// "**Fait** : x", "**Done:** x", "- Fait: x", "> **In progress** - x"… → "x"; null when the line is none of that
// label's names.
const value = (line, names) => {
  const s = line.replace(/^[-*>•_ ]+/, "");
  const name = names.find((n) => fold(s).startsWith(n));
  if (!name) return null;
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
  const values = [["fait", "done"], ["en cours", "in progress"], ["suite", "next"]].map((names, i) => value(tail[i], names));
  if (values.some((v) => v == null)) return null;
  return { body: lines.slice(0, -3).join("\n").trim(), done: values[0], running: values[1], next: values[2] };
};

// A step the agent takes itself ("je suis la PR", "j'ouvre la PR", "on relance la CI", "I'll open the PR", "Let me rerun
// the CI"); not one that waits on the user (« rien », "nothing", a question, their review or go) nor on something else
// (« j'attends la CI », "I'm waiting for the CI").
const SELF = /^(?:je |j['’]|on |i |i['’](?:ll|m|ve|d) |we |we['’](?:ll|re|ve) |let me |let['’]s )/;
const WAITS = /^(?:je |j['’]|on )(?:t['’]|vous |l['’]|la |le |les )?attend|^(?:i|we)(?:['’](?:ll|m|re)| will| am| are| shall)? (?:(?:just |still |then )?(?:keep |be )?wait)|\bwaiting (?:for|on)\b/;
const HANDS_OFF = /\b(?:ta revue|ta relecture|ta review|ta validation|ta decision|ton go|ton avis|ton accord|ton feu vert|a toi)\b|^(?:je |on )(?:te|vous) laisse\b|\b(?:your (?:review|go|decision|approval|call|feedback|validation|green light|ok|okay|answer)|up to you|over to you|your turn)\b|^(?:i|we)(?:['’]ll| will)? (?:leave|hand) (?:it |this |that )?(?:to|over to|with) you\b/;

export const selfStep = (next) => {
  const text = String(next ?? "").trim();
  const head = fold(text).replace(/^[\s«»"'“”‘’*_`]+/, "");
  if (!head || /^(?:rien|nothing|none)\b/.test(head) || text.endsWith("?")) return null;
  if (!SELF.test(head) || WAITS.test(head) || HANDS_OFF.test(head)) return null;
  return text;
};

// The Next of a turn's last message when it is such a step, else null.
export const suiteStep = (text) => selfStep(turnSummary(text)?.next);
