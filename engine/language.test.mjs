import assert from "node:assert/strict";
import { test } from "node:test";
import { LABELS, labels, languageDirective, languageName } from "./language.mjs";
import { assistantPrompt, ciRule, summaryRule } from "./assistant.mjs";
import { summaryPrompt } from "./summary.mjs";

// Runs fn with CREW_AI_LANGUAGE set (undefined: unset), then puts the tests' "en" back.
const withLanguage = (lang, fn) => {
  const before = process.env.CREW_AI_LANGUAGE;
  if (lang === undefined) delete process.env.CREW_AI_LANGUAGE; else process.env.CREW_AI_LANGUAGE = lang;
  try { return fn(); } finally { process.env.CREW_AI_LANGUAGE = before; }
};

test("the directive: one line, the user's language for what the agent says, the repository's conventions for code, commits and PRs", () => {
  assert.equal(languageDirective("fr"), "Language: talk to the user in French: your answers, questions, cards' texts, summaries and the end-of-turn block. Code, code comments, branch names, commit messages and PR titles and descriptions follow the repository's own language and conventions, not this setting.");
  assert.equal(languageDirective("en"), "Language: talk to the user in English: your answers, questions, cards' texts, summaries and the end-of-turn block. Code, code comments, branch names, commit messages and PR titles and descriptions follow the repository's own language and conventions, not this setting.");
  assert.ok(!languageDirective("fr").includes("\n"), "a single line");
  assert.equal(languageName("fr"), "French");
  assert.equal(languageName("de"), "English", "anything else is English, as aiLanguage says");
});

test("the directive and the labels read the setting when asked, not when the engine started", () => {
  assert.match(languageDirective(), /in English:/, "the tests' language (setup-tests.mjs)");
  withLanguage("fr", () => {
    assert.match(languageDirective(), /in French:/);
    assert.equal(labels().next, "Suite");
    assert.match(assistantPrompt(), /\nLanguage: talk to the user in French: /, "the assistant's brief says it");
    assert.match(summaryPrompt(), /2 or 3 short sentences in French\./, "and so do the ticket summaries");
  });
  assert.equal(labels().next, "Next");
  assert.doesNotMatch(assistantPrompt(), /Réponds|en français/, "no French instruction left in the brief");
});

test("the end-of-turn block's labels per language: Done / In progress / Next, Fait / En cours / Suite", () => {
  assert.deepEqual([LABELS.en.done, LABELS.en.running, LABELS.en.next], ["Done", "In progress", "Next"]);
  assert.deepEqual([LABELS.fr.done, LABELS.fr.running, LABELS.fr.next], ["Fait", "En cours", "Suite"]);
  assert.equal(labels("xx"), LABELS.en);
  const en = summaryRule("en").split("\n");
  assert.equal(en.length, 4);
  assert.match(en[1], /^\*\*Done\*\*: what is done, with the proof/);
  assert.match(en[2], /^\*\*In progress\*\*: what still runs \(after a push: "CI \(Crew is watching\)"; an agent, a command\), or "nothing"\./);
  assert.match(en[3], /^\*\*Next\*\*: the next step; if it waits for Alex's go/);
  const fr = summaryRule("fr").split("\n");
  assert.match(fr[1], /^\*\*Fait\*\*: what is done/);
  assert.match(fr[2], /^\*\*En cours\*\*: what still runs \(after a push: "CI \(Crew surveille\)"; an agent, a command\), or "rien"\./);
  assert.match(fr[3], /^\*\*Suite\*\*: the next step/);
  assert.match(ciRule("fr"), /End your turn with "\*\*En cours\*\*: CI \(Crew surveille\)"\./, "the CI rule names the same line");
  assert.match(ciRule("en"), /End your turn with "\*\*In progress\*\*: CI \(Crew is watching\)"\./);
});
