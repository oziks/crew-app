import assert from "node:assert/strict";
import { test } from "node:test";
import { createUsage } from "./usage.mjs";

test("usage reads the two windows in percent and keeps them 5 minutes", async () => {
  let calls = 0, t = 0;
  const usage = createUsage({
    read: () => "tok", now: () => t,
    fetchFn: async (url, { headers }) => {
      calls++;
      assert.equal(headers.Authorization, "Bearer tok");
      return { ok: true, json: async () => ({ seven_day: { utilization: 26, utilization_precise: 25.6, resets_at: "R" }, five_hour: null }) };
    },
  });
  assert.deepEqual(await usage(), { seven_day: { percent: 26, resets_at: "R" }, five_hour: null });
  t = 4 * 60_000; await usage();
  assert.equal(calls, 1);
  t = 5 * 60_000 + 1; await usage();
  assert.equal(calls, 2);
});

test("a refused call is an error, not a zero", async () => {
  const usage = createUsage({ read: () => "x", fetchFn: async () => ({ ok: false, status: 401 }) });
  await assert.rejects(usage(), /usage: 401/);
});

test("a 429 keeps the last value and waits before asking again", async () => {
  let calls = 0, t = 0, refuse = false;
  const usage = createUsage({
    read: () => "tok", now: () => t,
    fetchFn: async () => {
      calls++;
      if (refuse) return { ok: false, status: 429, headers: new Headers({ "retry-after": "120" }) };
      return { ok: true, json: async () => ({ seven_day: { utilization: 49 }, five_hour: null }) };
    },
  });
  const first = await usage();
  refuse = true; t = 6 * 60_000;
  assert.deepEqual(await usage(), first, "the last value, not an error");
  t += 60_000; await usage();
  assert.equal(calls, 2, "no call during Retry-After");
  t += 61_000; await usage();
  assert.equal(calls, 3, "asks again once it is over");
});

test("refused with nothing known yet: an error, and no new call until the wait is over", async () => {
  let calls = 0, t = 0;
  const usage = createUsage({ read: () => "x", now: () => t, fetchFn: async () => { calls++; return { ok: false, status: 429, headers: new Headers() }; } });
  await assert.rejects(usage(), /usage: 429/);
  t = 9 * 60_000;
  await assert.rejects(usage(), /waiting/);
  assert.equal(calls, 1);
});
