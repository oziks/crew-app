// The language agents talk to the user in. Every prompt is English; the configured aiLanguage (config.mjs) only picks
// the language of what the agents say to the user, through one directive line and the end-of-turn block's labels.
// Both are read when an agent starts, so a change of the setting reaches the next agent without a restart.
import { aiLanguage } from "../config.mjs";

// The end-of-turn block's labels (SUMMARY_RULE), and what an agent writes in its "running" line after a push. The
// parsers (suite.mjs, the app's TurnSummary) read both sets whatever the setting.
export const LABELS = {
  en: { done: "Done", running: "In progress", next: "Next", ciWatch: "CI (Crew is watching)", nothing: "nothing" },
  fr: { done: "Fait", running: "En cours", next: "Suite", ciWatch: "CI (Crew surveille)", nothing: "rien" },
};
export const labels = (lang = aiLanguage()) => LABELS[lang] ?? LABELS.en;

export const languageName = (lang = aiLanguage()) => (lang === "fr" ? "French" : "English");

// One line in every agent's first context: who it talks to in which language, and what stays the repository's.
export const languageDirective = (lang = aiLanguage()) =>
  `Language: talk to the user in ${languageName(lang)}: your answers, questions, cards' texts, summaries and the end-of-turn block. Code, code comments, branch names, commit messages and PR titles and descriptions follow the repository's own language and conventions, not this setting.`;
