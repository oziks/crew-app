import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { configured, fixCommand, userName } from "./config.mjs";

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
