import { test } from "node:test";
import assert from "node:assert/strict";
import { guessRoles as roles, stage } from "./notion-status.mjs";

test("To verify is the check once deployed, never a PR's review status", () => {
  const opts = [{ name: "Not started", group: "To-do" }, { name: "In progress", group: "In progress" }, { name: "To verify", group: "In progress" }, { name: "Done", group: "Complete" }];
  assert.equal(roles(opts).review, null);
  assert.equal(stage("To verify", "In progress"), "next_deploy");
  assert.equal(roles([{ name: "💻 In Code Review" }]).review, "💻 In Code Review");
});
