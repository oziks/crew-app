import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { aiLanguage, configured, fixCommand, macLanguage, parseAppleLanguages, resetMacLanguage, uiLanguage, userName } from "./config.mjs";

// Runs fn with these environment variables (undefined: unset), then puts the previous ones back.
const withEnv = (vars, fn) => {
  const before = Object.fromEntries(Object.keys(vars).map((k) => [k, process.env[k]]));
  const set = (vs) => { for (const [k, v] of Object.entries(vs)) { if (v === undefined) delete process.env[k]; else process.env[k] = v; } };
  set(vars);
  try { return fn(); } finally { set(before); }
};
const file = (cfg) => {
  const path = join(mkdtempSync(join(tmpdir(), "crew-config-")), "config.json");
  writeFileSync(path, JSON.stringify(cfg));
  return path;
};

test("userName: the environment, else the file's name, else « l'utilisateur »; capital at a sentence's start", () => {
  assert.equal(userName(), "Alex", "the tests' own name (setup-tests.mjs)");
  withEnv({ CREW_USER_NAME: undefined, CREW_CONFIG: file({ name: " Sam " }) }, () => assert.equal(userName(), "Sam"));
  withEnv({ CREW_USER_NAME: undefined, CREW_CONFIG: file({}) }, () => {
    assert.equal(userName(), "l'utilisateur");
    assert.equal(userName({ capital: true }), "L'utilisateur");
    assert.equal(userName({ fallback: "the user" }), "the user");
  });
});

test("the fix command and the dev URL come from the file when set, nothing otherwise", () => {
  assert.equal(fixCommand(), undefined);
  assert.equal(configured("devUrl"), undefined);
  withEnv({ CREW_CONFIG: file({ commands: { fix: "/ticket" }, devUrl: "http://localhost:3000" }) }, () => {
    assert.equal(fixCommand(), "/ticket");
    assert.equal(configured("devUrl"), "http://localhost:3000");
  });
  withEnv({ CREW_CONFIG: file({ commands: { fix: "" } }) }, () => assert.equal(fixCommand(), undefined, "an empty command is none"));
});

test("aiLanguage: English unless the config or CREW_AI_LANGUAGE says French; anything else is English", () => {
  withEnv({ CREW_AI_LANGUAGE: undefined, CREW_CONFIG: file({}) }, () => assert.equal(aiLanguage(), "en"));
  withEnv({ CREW_AI_LANGUAGE: undefined, CREW_CONFIG: file({ aiLanguage: "FR" }) }, () => assert.equal(aiLanguage(), "fr"));
  withEnv({ CREW_AI_LANGUAGE: "en", CREW_CONFIG: file({ aiLanguage: "fr" }) }, () => assert.equal(aiLanguage(), "en"));
  withEnv({ CREW_AI_LANGUAGE: undefined, CREW_CONFIG: file({ aiLanguage: "de" }) }, () => assert.equal(aiLanguage(), "en"));
});

test("uiLanguage: CREW_LANGUAGE, else the config's language, else the Mac's; anything else falls to the Mac's", () => {
  assert.equal(uiLanguage(), "fr", "the tests' own (setup-tests.mjs)");
  const mac = (lang) => () => lang;
  withEnv({ CREW_LANGUAGE: "en", CREW_CONFIG: file({ language: "fr" }) }, () => assert.equal(uiLanguage({ system: mac("fr") }), "en"));
  withEnv({ CREW_LANGUAGE: undefined, CREW_CONFIG: file({ language: "FR" }) }, () => assert.equal(uiLanguage({ system: mac("en") }), "fr"));
  withEnv({ CREW_LANGUAGE: undefined, CREW_CONFIG: file({}) }, () => {
    assert.equal(uiLanguage({ system: mac("fr") }), "fr");
    assert.equal(uiLanguage({ system: mac("en") }), "en");
  });
  withEnv({ CREW_LANGUAGE: undefined, CREW_CONFIG: file({ language: "de" }) }, () => assert.equal(uiLanguage({ system: mac("en") }), "en"));
});

test("macLanguage: the first of AppleLanguages, French when it is; read once; English when it cannot be read", () => {
  assert.equal(parseAppleLanguages('(\n    "fr-FR",\n    "en-US"\n)\n'), "fr-FR");
  assert.equal(parseAppleLanguages("(\n    en,\n    fr\n)"), "en");
  assert.equal(parseAppleLanguages(""), "");
  let reads = 0;
  try {
    resetMacLanguage();
    assert.equal(macLanguage(() => { reads++; return '(\n    "fr-CA"\n)'; }), "fr");
    assert.equal(macLanguage(() => { reads++; return "(en)"; }), "fr", "cached: the Mac is asked once");
    assert.equal(reads, 1);
    resetMacLanguage();
    assert.equal(macLanguage(() => '(\n    "de-DE",\n    "fr-FR"\n)'), "en", "only the first language counts");
    resetMacLanguage();
    assert.equal(macLanguage(() => { throw new Error("no defaults"); }), "en");
  } finally {
    resetMacLanguage();
  }
});
