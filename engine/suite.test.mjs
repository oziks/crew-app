import assert from "node:assert/strict";
import { test } from "node:test";
import { selfStep, suiteStep, turnSummary } from "./suite.mjs";

const OPEN_PR = "Captures prises, la branche est poussée.\n\n**Fait** : correctif poussé sur `fix/csv-export`, tests verts (42 passed).\n**En cours** : rien.\n"
  + "**Suite** : j'ouvre la PR « [Export CSV] » via gh, avec ces captures, puis je suis sa CI.\n\n";

test("the three lines are read as the app reads them: the last three non-empty ones, bold and list markers tolerated", () => {
  assert.deepEqual(turnSummary(OPEN_PR), {
    body: "Captures prises, la branche est poussée.",
    done: "correctif poussé sur `fix/csv-export`, tests verts (42 passed).",
    running: "rien.",
    next: "j'ouvre la PR « [Export CSV] » via gh, avec ces captures, puis je suis sa CI.",
  });
  assert.equal(turnSummary("- **Fait :** x\n- **En cours :** y\n- **Suite :** je relance la CI").next, "je relance la CI");
  assert.equal(turnSummary("> Fait - x\n> En cours – y\n> Suite: z").next, "z");
  assert.equal(turnSummary("**Fait** : x\n**Suite** : je relance\n**En cours** : y"), null, "in that order only");
  assert.equal(turnSummary("**Fait** : x\n**En cours** : y\n**Suite** : je relance\nUne ligne après."), null, "the last lines only");
  assert.equal(turnSummary("**Fait** : x\n**En cours** : y\n**Suite** :"), null, "an empty Suite is no block");
  assert.equal(turnSummary("**Fait** : x"), null);
});

test("a Suite the agent will do itself is a step; rien, a hand-off, a wait or a question is not", () => {
  assert.equal(suiteStep(OPEN_PR), "j'ouvre la PR « [Export CSV] » via gh, avec ces captures, puis je suis sa CI.");
  assert.equal(selfStep("Je suis la CI de #8123."), "Je suis la CI de #8123.");
  assert.equal(selfStep("j’ajoute le test de régression"), "j’ajoute le test de régression", "typographic apostrophe");
  assert.equal(selfStep("« Je rebase sur main » puis je pousse"), "« Je rebase sur main » puis je pousse", "quotes trimmed for the check, kept in the text");
  assert.equal(selfStep("On relance la CI après le rebase."), "On relance la CI après le rebase.");
  for (const no of ["rien", "Rien.", "rien de plus", "ta revue de la PR #8123", "À toi : merge quand tu veux.", "je t'attends pour merger", "je te laisse merger", "Je te laisse relire la PR #12.",
    "j'attends la CI verte", "on attend le déploiement", "je merge, ok pour toi ?", "j'ai besoin de ton go pour merger", "vérifier dans le navigateur",
    "Alex valide la maquette", "", "  "]) {
    assert.equal(selfStep(no), null, no);
  }
  assert.equal(suiteStep("Voilà.\n\n**Fait** : PR #12\n**En cours** : CI\n**Suite** : je merge quand la CI est verte, d'accord ?"), null, "a question waits on Alex");
  assert.equal(suiteStep("J'ouvre la PR."), null, "no block, no step");
});
