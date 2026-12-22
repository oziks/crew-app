import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import { claimPoller, releasePoller } from "./lock.mjs";

const fresh = () => {
  const db = new DatabaseSync(":memory:");
  db.exec("CREATE TABLE meta (k TEXT PRIMARY KEY, v TEXT)");
  return db;
};

test("second instance cannot poll while the first keeps its claim", () => {
  const db = fresh();
  assert.equal(claimPoller(db, "a", 1_000, 180_000), true);
  assert.equal(claimPoller(db, "b", 2_000, 180_000), false);
  assert.equal(claimPoller(db, "a", 61_000, 180_000), true);
  assert.equal(claimPoller(db, "b", 62_000, 180_000), false);
});

test("a stale claim is taken over", () => {
  const db = fresh();
  claimPoller(db, "a", 1_000, 180_000);
  assert.equal(claimPoller(db, "b", 200_000, 180_000), true);
  assert.equal(claimPoller(db, "a", 201_000, 180_000), false);
});

test("a released claim is taken over at once, only by its owner", () => {
  const db = fresh();
  claimPoller(db, "a", 1_000, 180_000);
  releasePoller(db, "b");
  assert.equal(claimPoller(db, "b", 2_000, 180_000), false);
  releasePoller(db, "a");
  assert.equal(claimPoller(db, "b", 3_000, 180_000), true);
});
