import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { openDb } from "./notion.mjs";

test("a process reads the inbox while another one writes it", () => {
  const path = join(mkdtempSync(join(tmpdir(), "inbox-opendb-")), "inbox.db");
  const writer = openDb(path);
  const reader = openDb(path);
  writer.exec("BEGIN EXCLUSIVE");
  writer.prepare("INSERT INTO meta (k, v) VALUES ('x', 'y')").run();
  assert.equal(reader.prepare("SELECT count(*) AS n FROM topics").get().n, 0);
  writer.exec("COMMIT");
  assert.equal(reader.prepare("SELECT v FROM meta WHERE k = 'x'").get().v, "y");
});
