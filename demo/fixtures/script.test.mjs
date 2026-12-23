import assert from "node:assert/strict";
import { test } from "node:test";
import { demoAsk, pickTurn, timelineFor } from "../../engine/demo.mjs";
import { scriptFor } from "./script.mjs";

// What the scenes send the scripted agents: the app's card texts (CrewModel+Scopes.swift, French in either language today),
// the engine's red CI message and a child's report to its pilot (engine.mjs, English), the words typed on camera
// (Demo.swift, in the app's language).
const SENT = {
  fr: { remind: "Rappelle-moi demain 10h de vérifier #468 en prod.", go: "Vas-y." },
  en: { remind: "Remind me tomorrow 10am to check #468 in prod.", go: "Go." },
};
const VERIFY = ["Vas-y : joue ce scénario dans ton navigateur de test et montre-moi les captures.\n\n1. x", "Go ahead: play this scenario in your test browser."];
const FIXCI = ["Vas-y : corrige la CI, pousse, puis suis la CI jusqu'au vert.", "Go ahead: fix the CI, push, then follow the CI until it is green."];
const CI_RED = "The CI of #479 is red on e4f5a6b: isolate the failing test, then propose a fixci card.";
const report = (topic) => `[Agent 9 on #${topic} "x": turn over (input). Its last message:]\n…`;
const said = (steps) => steps.filter((s) => s.say != null).map((s) => s.say);

for (const lang of ["fr", "en"]) {
  const script = scriptFor(lang);
  const turnOf = (who, text, played = []) => pickTurn(timelineFor(script, who).turns, new Set(played), text)?.i;

  test(`${lang}: every message a scene sends starts its scripted turn`, () => {
    assert.equal(turnOf({ kind: "assistant" }, SENT[lang].remind), 0);
    for (const text of VERIFY) assert.equal(turnOf({ kind: "fix", topic: 107 }, text), 0, text);
    assert.equal(turnOf({ kind: "fix", topic: 110 }, CI_RED), 0);
    for (const text of FIXCI) assert.equal(turnOf({ kind: "fix", topic: 110 }, text, [0]), 1, text);
    assert.equal(turnOf({ kind: "pilot" }, "Dépile la file Export."), 0);
    assert.equal(turnOf({ kind: "pilot" }, SENT[lang].go, [0]), 1);
    [123, 104, 111, 112, 118].forEach((topic, i) => assert.equal(turnOf({ kind: "pilot" }, report(topic), [0, 1]), 2 + i, `#${topic}`));
  });

  test(`${lang}: the pilot's plan starts with the words the demo waits for`, () => {
    const plan = said(timelineFor(script, { kind: "pilot" }).turns[0].steps)[0];
    assert.equal(plan.slice(0, 12), lang === "en" ? "Plan for the" : "Plan pour le");
  });

  test(`${lang}: agents end their turns on the trio of the language`, () => {
    const trio = lang === "en" ? /\*\*Done\*\*: .*\n\*\*In progress\*\*: .*\n\*\*Next\*\*: / : /\*\*Fait\*\* : .*\n\*\*En cours\*\* : .*\n\*\*Suite\*\* : /;
    for (const agent of script.agents.filter((a) => a.kind !== "assistant")) {
      const last = said(agent.turns.at(-1).steps).at(-1);
      assert.match(last, trio, `${agent.kind} ${agent.topic ?? ""}`);
    }
  });
}

test("en: no French left in the scripted content", () => {
  // Its triggers (`on`) aside: they match either language.
  const text = JSON.stringify(scriptFor("en"), (k, v) => (k === "on" ? undefined : v));
  assert.doesNotMatch(text, /[«»]|\*\*(Fait|Suite|En cours)\*\*/);
  const words = text.match(/\b(le|la|les|des|une|est|pour|avec|dans|sur|vérifier|corrige)\b/gi) ?? [];
  assert.deepEqual(words, []);
  assert.equal(scriptFor("en").lang, "en");
});

test("the French script stays the default, and a summary without text follows the script's language", async () => {
  const { default: script } = await import("./script.mjs");
  assert.deepEqual(JSON.parse(JSON.stringify(script)).agents, JSON.parse(JSON.stringify(scriptFor("fr"))).agents);
  assert.equal(JSON.parse(await demoAsk(scriptFor("en"))("Title: Export")).summary, "Ticket “Export”.");
  assert.equal(JSON.parse(await demoAsk(scriptFor("fr"))("Title: Export")).summary, "Ticket « Export ».");
});
