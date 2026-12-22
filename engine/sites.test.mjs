import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, statSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { openDb } from "../notion.mjs";
import { fakeChrome } from "./fake-chrome.mjs";
import { cleanHost, createSites } from "./sites.mjs";

const setup = () => {
  const root = mkdtempSync(join(tmpdir(), "sites-"));
  const db = openDb(join(root, "inbox.db"));
  const chrome = fakeChrome();
  return { db, dir: join(root, "browser"), chrome, sites: createSites({ db, dir: join(root, "browser"), launch: chrome.launch, every: 5 }) };
};

test("a host is a clean name or nothing: no path, no traversal", () => {
  assert.equal(cleanHost("App.Example.com"), "app.example.com");
  assert.equal(cleanHost("localhost"), "localhost");
  for (const h of ["../x", "a/b", "", "a..b", "-a.com", "a b"]) assert.equal(cleanHost(h), null, h);
});

test("login: a visible window of its own on the page; done, its state saved under sessions/ (mode 600) and the window closed", async () => {
  const { sites, chrome, dir } = setup();
  assert.equal(await sites.login("https://app.example.com/login?next=/x"), "app.example.com");
  const [b] = chrome.launched;
  assert.equal(b.page.url, "https://app.example.com/login?next=/x");
  assert.equal(b.context.opts.storageState, undefined, "no session yet: a blank context");
  await sites.login("https://app.example.com/login");
  assert.equal(chrome.launched.length, 1, "one window per site");
  b.context.state = { cookies: [{ name: "sid", value: "s3cr3t", domain: "app.example.com", path: "/" }],
    origins: [{ origin: "https://app.example.com", localStorage: [{ name: "t", value: "1" }] }, { origin: "https://m.stripe.network", localStorage: [] }] };
  const file = await sites.finish("app.example.com");
  assert.deepEqual(JSON.parse(readFileSync(file, "utf8")).origins.map((o) => o.origin), ["https://app.example.com"], "the open pages' storage, the empty ones left out");
  assert.equal(file, join(dir, "sessions", "app.example.com.json"));
  assert.equal(statSync(file).mode & 0o777, 0o600);
  assert.equal(JSON.parse(readFileSync(file, "utf8")).cookies[0].value, "s3cr3t");
  assert.ok(b.closed, "the window closed");
  assert.equal(b.context.storageStateCalls, 0, "never Playwright's storageState: it opens a tab per origin and takes Alex's focus");
  assert.deepEqual([...sites.policy().logged], ["app.example.com"]);

  await sites.login("https://app.example.com/login");
  assert.equal(chrome.launched[1].context.opts.storageState, file, "a later login starts from the saved session");
  assert.equal(await sites.finish("app.example.com", { save: false }), null, "set aside: nothing written");
  assert.equal(await sites.finish("nobody.example.com"), null);
  await assert.rejects(sites.login("file:///etc/passwd"), /http/);
});

test("Alex closes the window themselves: the last state read is what is kept", async () => {
  const { sites, chrome } = setup();
  const closed = [];
  sites.onClosed = (h) => closed.push(h);
  await sites.login("https://crm.example.org/");
  const [b] = chrome.launched;
  b.context.state = { cookies: [{ name: "sid", value: "late", domain: "crm.example.org", path: "/" }], origins: [] };
  await new Promise((r) => setTimeout(r, 30)); // read while open
  b.context.open = false;
  b.page.handlers.close();
  assert.deepEqual(closed, ["crm.example.org"]);
  const file = await sites.finish("crm.example.org");
  assert.equal(JSON.parse(readFileSync(file, "utf8")).cookies[0].value, "late");
});

test("sites merged by host for Réglages; sessions merged for the agents; each forgotten alone", async () => {
  const { sites, dir } = setup();
  mkdirSync(join(dir, "sessions"), { recursive: true });
  writeFileSync(join(dir, "sessions", "a.example.com.json"), JSON.stringify({ cookies: [{ name: "a" }], origins: [{ origin: "https://a.example.com" }] }));
  writeFileSync(join(dir, "sessions", "b.example.com.json"), JSON.stringify({ cookies: [{ name: "b" }], origins: [] }));
  sites.allow("b.example.com");
  sites.allow("c.example.com");
  assert.deepEqual(sites.list().map((s) => [s.host, Boolean(s.session_at), s.autonomous]),
    [["a.example.com", true, false], ["b.example.com", true, true], ["c.example.com", false, true]]);
  assert.deepEqual(sites.merged(), { cookies: [{ name: "a" }, { name: "b" }], origins: [{ origin: "https://a.example.com" }] });
  sites.forgetSession("b.example.com");
  assert.ok(!existsSync(join(dir, "sessions", "b.example.com.json")));
  sites.revoke("c.example.com");
  assert.deepEqual(sites.list().map((s) => [s.host, Boolean(s.session_at), s.autonomous]), [["a.example.com", true, false], ["b.example.com", false, true]]);
  assert.throws(() => sites.forgetSession("../../etc"), /bad host/);
});
