import assert from "node:assert/strict";
import { test } from "node:test";
import { makeRelay } from "./fakes.js";

const ok = (over = {}) => ({
  protocol: 1,
  summary: "  It crashes  ",
  description: "Steps:\n1. open",
  system: { star_version: "1.0.0", os: "macOS 15" },
  client: "gui",
  ...over,
});
const post = (relay, body, options) => relay.call("POST", "/v1/help", { body, ...options });

test("A1: a valid request opens one labelled issue and returns number and url", async () => {
  const relay = makeRelay();
  const r = await post(relay, ok());
  assert.equal(r.status, 200);
  assert.equal(relay.gh.helpIssues.length, 1);
  const issue = relay.gh.helpIssues[0];
  assert.deepEqual(issue.labels, ["user-help"]);
  assert.equal(issue.title, "Help: It crashes");
  assert.deepEqual(r.body, { number: issue.number, url: issue.html_url });
  assert.match(issue.body, /os: macOS 15/);
  assert.match(issue.body, /Sent from star's in-app help \(relay\)/);
  assert.equal(relay.gh.issues.length, 0);
  assert.ok((await post(relay, ok({ system: null, description: "" }))).status === 200);
});

test("A2: user text stays inside fences", async () => {
  const relay = makeRelay();
  const evil = "``` @octocat [x](http://e.com)\n```\n# head";
  const r = await post(relay, ok({ description: evil, system: { a: "```\n@bob ````\x07\n[l](u)" } }));
  assert.equal(r.status, 200);
  const { body, title } = relay.gh.helpIssues[0];
  let inside = false;
  let fence = "";
  for (const line of body.split("\n")) {
    const m = line.match(/^(`{3,})(text)?$/);
    if (!inside && m && m[2]) { inside = true; fence = m[1]; continue; }
    if (inside && m && !m[2] && m[1] === fence) { inside = false; continue; }
    if (!inside) assert.doesNotMatch(line, /@|\]\(|`/, line);
  }
  assert.equal(inside, false);
  assert.doesNotMatch(body, /\x07/);
  const t = await post(relay, ok({ summary: "a\nb\x00c @x" }));
  assert.doesNotMatch(relay.gh.helpIssues[1].title, /[\n\x00]/);
  assert.ok(title);
});

test("A3: invalid bodies create nothing", async () => {
  const relay = makeRelay();
  const many = Object.fromEntries(Array.from({ length: 65 }, (_, i) => [`k${i}`, "v"]));
  const cases = [
    [ok({ summary: "  " }), 400],
    [ok({ summary: undefined }), 400],
    [ok({ summary: "x".repeat(121) }), 400],
    [ok({ description: "x".repeat(20001) }), 400],
    [ok({ system: { "Bad Key": "v" } }), 400],
    [ok({ system: { k: "x".repeat(501) } }), 400],
    [ok({ system: { k: 1 } }), 400],
    [ok({ system: many }), 400],
    [ok({ client: "web" }), 400],
    [ok({ protocol: 2 }), 400],
    ["{nope", 400],
    [JSON.stringify(ok({ description: "x".repeat(70000) })), 413],
  ];
  for (const [body, status] of cases) {
    const r = await post(relay, body);
    assert.equal(r.status, status, JSON.stringify(r.body));
    assert.ok(r.body.error);
  }
  assert.equal(relay.gh.helpIssues.length, 0);
});

test("A4: the 6th request from one IP in 24 h is refused; another IP is not", async () => {
  const relay = makeRelay();
  for (let i = 0; i < 5; i++) assert.equal((await post(relay, ok(), { ip: "192.0.2.9" })).status, 200);
  const r = await post(relay, ok(), { ip: "192.0.2.9" });
  assert.equal(r.status, 429);
  assert.equal(r.body.error, "rate_limited");
  assert.equal(relay.gh.helpIssues.length, 5);
  assert.equal((await post(relay, ok(), { ip: "192.0.2.10" })).status, 200);
  // the /64 is one unit
  for (let i = 0; i < 5; i++) await post(relay, ok(), { ip: `2001:db8:1:2::${i + 1}` });
  assert.equal((await post(relay, ok(), { ip: "2001:db8:1:2:ffff::1" })).status, 429);
  relay.clock.time += 24 * 3600 * 1000;
  assert.equal((await post(relay, ok(), { ip: "192.0.2.9" })).status, 200);
});

test("A6: HELP_REPO unset answers 503 help_disabled", async () => {
  const relay = makeRelay({ HELP_REPO: undefined });
  const r = await post(relay, ok());
  assert.equal(r.status, 503);
  assert.equal(r.body.error, "help_disabled");
});

test("a GitHub failure is a 502", async () => {
  const relay = makeRelay();
  relay.gh.failOnce("POST", /\/help\/issues/, 500);
  const r = await post(relay, ok());
  assert.equal(r.status, 502);
});
