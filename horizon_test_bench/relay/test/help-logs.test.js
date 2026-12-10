// A1, A2: help requests with private log attachments.
import assert from "node:assert/strict";
import { test } from "node:test";
import { makeRelay } from "./fakes.js";

const MIB = 1024 * 1024;
const ok = (logs) => ({ protocol: 1, summary: "crash", description: "d", system: null, client: "gui", logs });
const post = (relay, body, options) => relay.call("POST", "/v1/help", { body, ...options });
const bytes = (n) => new Uint8Array(n).fill(7);
const put = (relay, up, index, body, token = up.token) =>
  relay.call("PUT", `/v1/help/${up.id}/logs/${index}`, { body, headers: { "x-help-token": token } });
const logs2 = [
  { name: "Star-logs-a.txt.gz", size: 10 },
  { name: "stard-b.txt.gz", size: 20 },
];

test("A1: logs open a draft help-<n> release, take each file once, then comment without content", async () => {
  const relay = makeRelay();
  const r = await post(relay, ok(logs2));
  assert.equal(r.status, 200, JSON.stringify(r.body));
  const { number, upload } = r.body;
  assert.match(upload.id, /^[0-9a-f]{16}$/);
  assert.match(upload.token, /^[0-9a-f]{32}$/);
  const [release] = relay.gh.releases;
  assert.equal(release.tag_name, `help-${number}`);
  assert.equal(release.draft, true);

  assert.equal((await put(relay, upload, 0, bytes(10))).status, 200);
  assert.equal(relay.gh.comments.length, 0);
  assert.equal((await put(relay, upload, 1, bytes(20))).status, 200);
  assert.deepEqual(release.assets.map((a) => [a.name, a.size]), [["Star-logs-a.txt.gz", 10], ["stard-b.txt.gz", 20]]);
  assert.equal(relay.gh.comments.length, 1);
  const [c] = relay.gh.comments;
  assert.equal(c.issue, number);
  assert.match(c.body, /2 log file\(s\) attached privately for the maintainers/);
  assert.ok(c.body.includes(release.html_url));
  assert.doesNotMatch(c.body, /\x07/);
  assert.equal(relay.gh.helpIssues.length, 1);
});

test("A1: without logs nothing is created in the private repository", async () => {
  const relay = makeRelay();
  const r = await post(relay, ok(undefined));
  assert.deepEqual(Object.keys(r.body).sort(), ["number", "url"]);
  assert.equal(relay.gh.releases.length, 0);
});

test("A2: wrong token, reused token, wrong size upload nothing", async () => {
  const relay = makeRelay();
  const { upload } = (await post(relay, ok(logs2))).body;
  const release = relay.gh.releases[0];
  assert.equal((await put(relay, upload, 0, bytes(10), "0".repeat(32))).status, 403);
  assert.equal((await put(relay, upload, 0, bytes(10), "")).status, 403);
  assert.equal((await put(relay, upload, 0, bytes(9))).status, 400);
  assert.equal((await put(relay, upload, 0, bytes(11))).status, 413);
  assert.equal((await put(relay, upload, 5, bytes(10))).status, 404);
  assert.equal((await relay.call("PUT", `/v1/help/${"a".repeat(16)}/logs/0`, { body: bytes(10), headers: { "x-help-token": upload.token } })).status, 404);
  assert.equal(release.assets.length, 0);
  assert.equal((await put(relay, upload, 0, bytes(10))).status, 200);
  assert.equal((await put(relay, upload, 0, bytes(10))).status, 409);
  assert.equal(release.assets.length, 1);
});

test("A2: a failed upload frees the file for another try", async () => {
  const relay = makeRelay();
  const { upload } = (await post(relay, ok([logs2[0]]))).body;
  relay.gh.failOnce("POST", /uploads\.github\.com/, 500);
  assert.equal((await put(relay, upload, 0, bytes(10))).status, 502);
  assert.equal((await put(relay, upload, 0, bytes(10))).status, 200);
});

test("A2: bad names, too many files and byte caps are refused and create nothing", async () => {
  const relay = makeRelay();
  const f = (name, size = 10) => ({ name, size });
  const five = Array.from({ length: 5 }, (_, i) => f(`l${i}.txt.gz`));
  const cases = [
    [[f("x.txt")], 400],
    [[f("../x.txt.gz")], 400],
    [[f("a b.txt.gz")], 400],
    [[f(`${"a".repeat(81)}.txt.gz`)], 400],
    [[f(".txt.gz")], 400],
    [[f("a.txt.gz"), f("a.txt.gz")], 400],
    [[f("a.txt.gz", 0)], 400],
    [[f("a.txt.gz", 1.5)], 400],
    [[f("a.txt.gz", 8 * MIB + 1)], 413],
    [Array.from({ length: 3 }, (_, i) => f(`l${i}.txt.gz`, 6 * MIB)), 413],
    [five, 400],
    ["nope", 400],
  ];
  for (const [logs, status] of cases) {
    const r = await post(relay, ok(logs));
    assert.equal(r.status, status, JSON.stringify([logs, r.body]));
  }
  assert.equal(relay.gh.helpIssues.length, 0);
  assert.equal(relay.gh.releases.length, 0);
  // The limits themselves are accepted.
  const edge = Array.from({ length: 2 }, (_, i) => f(`l${i}.txt.gz`, 8 * MIB));
  assert.equal((await post(relay, ok(edge))).status, 200);
});

test("files that never arrive are named on the issue after an hour", async () => {
  const relay = makeRelay();
  const { upload } = (await post(relay, ok(logs2))).body;
  await put(relay, upload, 0, bytes(10));
  relay.clock.time += 59 * 60 * 1000;
  await relay.cron();
  assert.equal(relay.gh.comments.length, 0);
  relay.clock.time += 60 * 1000;
  await relay.cron();
  assert.equal(relay.gh.comments.length, 1);
  assert.match(relay.gh.comments[0].body, /1 log file\(s\) attached privately/);
  assert.match(relay.gh.comments[0].body, /never arrived: stard-b\.txt\.gz/);
  await relay.cron();
  assert.equal(relay.gh.comments.length, 1, "commented once");
});
