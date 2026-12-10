// The cron handler.
import assert from "node:assert/strict";
import { test } from "node:test";
import { CALL_BUDGET, cleanup } from "../src/cleanup.js";
import { KEEP_FINISHED_MS } from "../src/registry.js";
import { makeRelay, makeSample } from "./fakes.js";

const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;
const sample = makeSample();
const nothing = { deleted: [], completed: [], failed: [] };

async function start(relay, ip) {
  const r = await relay.create(sample, { ip });
  assert.equal(r.status, 201, JSON.stringify(r.body));
  return r.body.id;
}
const tags = (relay) => relay.gh.releases.map((r) => r.tag_name).sort();

test("deletes what was not completed within 24 h, keeps completed and younger ones", async () => {
  const relay = makeRelay();
  const abandoned = await start(relay, "192.0.2.1");
  await relay.put(abandoned, 0, 0, sample.contents[0]);
  const done = await start(relay, "192.0.2.2");
  await relay.uploadAll(done, sample);
  await relay.call("POST", `/v1/submissions/${done}/complete`);
  relay.clock.time += HOUR;
  const young = await start(relay, "192.0.2.3");

  relay.clock.time += 23 * HOUR - MINUTE;
  assert.deepEqual(await relay.cron(), nothing);
  relay.clock.time += MINUTE;
  assert.deepEqual(await relay.cron(), { ...nothing, deleted: [abandoned] });
  assert.deepEqual(tags(relay), [`incoming-${done}`, `incoming-${young}`].sort());
  assert.equal((await relay.call("GET", `/v1/submissions/${abandoned}/parts`)).status, 404);
  assert.equal((await relay.storage.list({ prefix: `part:${abandoned}:` })).size, 0);
  assert.equal(await relay.storage.get(`doc:${abandoned}`), undefined);
});

test("retries after a GitHub failure", async () => {
  const relay = makeRelay();
  const id = await start(relay);
  relay.clock.time += 24 * HOUR;
  relay.gh.failOnce("DELETE", /\/releases\//, 500);
  assert.deepEqual(await relay.cron(), { ...nothing, failed: [id] });
  assert.equal(relay.gh.releases.length, 1);
  assert.deepEqual(await relay.cron(), { ...nothing, deleted: [id] });
  assert.equal(relay.gh.releases.length, 0);
});

test("a release already gone counts as deleted", async () => {
  const relay = makeRelay();
  const id = await start(relay);
  relay.gh.releases = [];
  relay.clock.time += 24 * HOUR;
  assert.deepEqual(await relay.cron(), { ...nothing, deleted: [id] });
});

test("a failed create is removed at once, finding the release by its tag", async () => {
  const relay = makeRelay();
  // GitHub made the release but the answer never came.
  relay.gh.rules.push((method, url) => {
    if (method !== "POST" || !url.endsWith("/releases")) return undefined;
    return "throw";
  });
  assert.equal((await relay.create(sample)).status, 502);
  const [{ id }] = [...(await relay.storage.list({ prefix: "sub:" })).values()];
  relay.gh.releases.push({ id: 500, tag_name: `incoming-${id}`, assets: [] });
  assert.deepEqual(await relay.cron(), { ...nothing, deleted: [id] });
  assert.equal(relay.gh.releases.length, 0);
});

test("a dead complete whose issue exists is marked complete, even past 24 h", async () => {
  const relay = makeRelay();
  const id = await start(relay);
  await relay.uploadAll(id, sample);
  await relay.registry.beginComplete(id);
  relay.gh.issues.push({ number: 9, title: `Horizon submission ${id} (stationary, 2 frames, exact)`, html_url: "u" });
  assert.deepEqual(await relay.cron(), nothing, "a complete still running is left alone");
  relay.clock.time += 30 * HOUR;
  assert.deepEqual(await relay.cron(), { ...nothing, completed: [id] });
  assert.equal(relay.gh.releases.length, 1);
  assert.equal((await relay.call("GET", `/v1/submissions/${id}/parts`)).body.state, "complete");
});

test("a dead complete without an issue is left to the client, and deleted once old", async () => {
  const relay = makeRelay();
  const id = await start(relay);
  await relay.uploadAll(id, sample);
  await relay.registry.beginComplete(id);
  relay.clock.time += 5 * MINUTE;
  assert.deepEqual(await relay.cron(), nothing);
  assert.equal((await relay.call("GET", `/v1/submissions/${id}/parts`)).body.state, "completing");
  assert.equal(relay.gh.releases.length, 1);
  relay.clock.time += 24 * HOUR;
  assert.deepEqual(await relay.cron(), { ...nothing, deleted: [id] });
});

test("the release is kept while GitHub cannot say whether an issue exists", async () => {
  const relay = makeRelay();
  const id = await start(relay);
  await relay.uploadAll(id, sample);
  relay.gh.failOnce("POST", /\/issues$/, "throw");
  await relay.call("POST", `/v1/submissions/${id}/complete`);
  relay.clock.time += 24 * HOUR;
  relay.gh.failOnce("GET", /\/issues\?/, 503);
  assert.deepEqual(await relay.cron(), { ...nothing, failed: [id] });
  assert.equal(relay.gh.releases.length, 1);
});

test("one run stays within the subrequest limit, and failures do not starve the rest", async () => {
  const relay = makeRelay();
  const ids = [];
  for (let i = 0; i < 40; i++) {
    ids.push(await start(relay, `192.0.2.${i}`));
    relay.clock.time += 1;
  }
  relay.clock.time += 24 * HOUR;
  const stuck = new Set(relay.gh.releases.slice(0, 15).map((r) => `/releases/${r.id}`));
  const real = relay.gh.fetch;
  const fetch = async (url, init) =>
    init.method === "DELETE" && stuck.has(new URL(url).pathname.replace("/repos/owner/data", ""))
      ? new Response("{}", { status: 500 })
      : real(url, init);
  const run = async () => {
    let calls = 0;
    const result = await cleanup({ env: relay.env, registry: relay.registry, fetch: (...a) => (calls++, fetch(...a)) });
    assert.ok(calls <= CALL_BUDGET + 20, `${calls} calls`);
    relay.clock.time += 1;
    return result;
  };
  assert.equal((await run()).failed.length, 15);
  assert.equal((await run()).deleted.length, 15);
  assert.equal((await run()).deleted.length, 10);
  assert.equal(relay.gh.releases.length, 15);
});

test("old finished records and IP counts are purged, GitHub untouched", async () => {
  const relay = makeRelay();
  const id = await start(relay);
  await relay.uploadAll(id, sample);
  await relay.call("POST", `/v1/submissions/${id}/complete`);
  relay.clock.time += KEEP_FINISHED_MS - 1;
  await relay.cron();
  assert.ok(await relay.storage.get(`sub:${id}`));
  assert.equal((await relay.storage.list({ prefix: "ip:" })).size, 0);
  relay.clock.time += 1;
  const calls = relay.gh.calls.length;
  await relay.cron();
  assert.equal(await relay.storage.get(`sub:${id}`), undefined);
  assert.equal(relay.gh.calls.length, calls);
  assert.equal(relay.gh.releases.length, 1);
});

test("the cron prunes old help keys and keeps recent ones", async () => {
  const relay = makeRelay();
  await relay.call("POST", "/v1/help", {
    body: { protocol: 1, summary: "s", description: "", system: null, client: "cli" },
  });
  assert.equal((await relay.storage.list({ prefix: "help:" })).size, 1);
  relay.clock.time += 23 * HOUR;
  await relay.cron();
  assert.equal((await relay.storage.list({ prefix: "help:" })).size, 1);
  relay.clock.time += 2 * HOUR;
  await relay.cron();
  assert.equal((await relay.storage.list({ prefix: "help:" })).size, 0);
});

test("A3: help-* releases past retention are deleted with their records, incoming-* never", async () => {
  const relay = makeRelay();
  const DAY = 24 * HOUR;
  const post = () =>
    relay.call("POST", "/v1/help", {
      body: { protocol: 1, summary: "s", description: "", system: null, client: "cli", logs: [{ name: "a.txt.gz", size: 3 }] },
    });
  const { number } = (await post()).body;
  relay.gh.releases.push({ id: 901, tag_name: "incoming-old", created_at: "2020-01-01T00:00:00Z", assets: [] });
  relay.clock.time += 89 * DAY;
  await relay.cron();
  assert.ok(tags(relay).includes(`help-${number}`));
  assert.equal((await relay.storage.list({ prefix: "hl:" })).size, 1);
  const young = (await post()).body.number;
  relay.clock.time += DAY;
  await relay.cron();
  assert.ok(!tags(relay).includes(`help-${number}`));
  assert.ok(tags(relay).includes(`help-${young}`));
  assert.equal((await relay.storage.list({ prefix: "hl:" })).size, 1);
  assert.ok(tags(relay).includes("incoming-old"));
});

test("A3: a retention of 30 days is honoured, and incoming-* releases are left alone by the help sweep", async () => {
  const relay = makeRelay({ HELP_LOG_RETENTION_DAYS: "30" });
  const r = await relay.call("POST", "/v1/help", {
    body: { protocol: 1, summary: "s", description: "", system: null, client: "cli", logs: [{ name: "a.txt.gz", size: 3 }] },
  });
  relay.gh.releases.push({ id: 900, tag_name: "incoming-old", created_at: "2020-01-01T00:00:00Z", assets: [] });
  relay.clock.time += 30 * 24 * HOUR;
  await relay.cron();
  assert.deepEqual(tags(relay), ["incoming-old"]);
  assert.ok(r.body.number);
});
