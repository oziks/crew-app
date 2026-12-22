import { test } from "node:test";
import assert from "node:assert/strict";
import { statusWrite } from "./policy.mjs";
import { parseSchema } from "./notion-status.mjs";

test("an agent's write of a ticket's Notion status is caught, its other fields are not", () => {
  assert.equal(statusWrite("mcp__notion__notion-update-page", { properties: { Lifecycle: "⏳ Fixed next deploy" } }), true);
  assert.equal(statusWrite("mcp__notion__notion-update-page", { command: "update_properties", properties: { "Dev status": "To verify" } }), true);
  assert.equal(statusWrite("mcp__notion__notion-update-page", { properties: { Owners: ["x"], "Related PR(s)": "u" } }), false);
  assert.equal(statusWrite("mcp__notion__notion-fetch", { properties: { Lifecycle: "x" } }), false);
});

test("Stories: Lifecycle (a select) is its status, not Status nor Design Status", () => {
  const s = parseSchema("db", { title: [{ plain_text: "Stories" }], properties: {
    Status: { type: "status", status: { options: [{ id: "9", name: "🔄 Coding" }], groups: [] } },
    "Design Status": { type: "status", status: { options: [{ id: "1", name: "In progress" }], groups: [] } },
    Lifecycle: { type: "select", select: { options: [{ id: "a", name: "🔨 Ongoing" }, { id: "b", name: "💻 In Code Review" }] } },
  } });
  assert.equal(s.prop, "Lifecycle");
});
