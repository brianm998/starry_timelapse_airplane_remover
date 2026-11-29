// Per-IP limits and part sizes.
import assert from "node:assert/strict";
import { test } from "node:test";
import { ipKey } from "../src/router.js";
import { makeRelay, makeSample } from "./fakes.js";

const HOUR = 3600 * 1000;
const sample = makeSample();
const outcome = (r) => [r.status, r.body.error];

async function createAndAbort(relay, options) {
  const r = await relay.create(sample, options);
  assert.equal(r.status, 201, JSON.stringify(r.body));
  assert.equal((await relay.call("DELETE", `/v1/submissions/${r.body.id}`)).status, 200);
}

test("a 4th submission in a day from one IP is refused, even when the others were aborted", async () => {
  const relay = makeRelay();
  for (let i = 0; i < 3; i++) {
    await createAndAbort(relay);
    relay.clock.time += HOUR;
  }
  assert.deepEqual(outcome(await relay.create(sample)), [429, "daily_limit"]);
  assert.equal((await relay.create(sample, { ip: "198.51.100.1" })).status, 201);
  // The day rolls: 24 h after the first one there is room again.
  relay.clock.time += 21 * HOUR;
  assert.equal((await relay.create(sample)).status, 201);
});

test("a 2nd concurrent submission from one IP is refused without revealing the first", async () => {
  const relay = makeRelay();
  const first = await relay.create(sample);
  const second = await relay.create(sample);
  assert.deepEqual(outcome(second), [429, "concurrent_limit"]);
  assert.ok(!JSON.stringify(second.body).includes(first.body.id));
  await relay.uploadAll(first.body.id, sample);
  assert.equal((await relay.call("POST", `/v1/submissions/${first.body.id}/complete`)).status, 200);
  assert.equal((await relay.create(sample)).status, 201);
});

test("simultaneous creates cannot both take the slot", async () => {
  const relay = makeRelay();
  const results = await Promise.all([relay.create(sample), relay.create(sample), relay.create(sample)]);
  assert.deepEqual(results.map((r) => r.status).sort(), [201, 429, 429]);
  assert.equal(relay.gh.releases.length, 1);
});

test("an expired submission no longer holds the slot", async () => {
  const relay = makeRelay();
  await relay.create(sample);
  relay.clock.time += 24 * HOUR;
  assert.equal((await relay.create(sample)).status, 201);
});

test("IPv6 addresses count by /64, and no address is stored", async () => {
  assert.equal(ipKey("2001:db8:1:2:3:4:5:6"), "2001:db8:1:2::/64");
  assert.equal(ipKey("2001:0DB8:0001:0002::9"), "2001:db8:1:2::/64");
  assert.equal(ipKey("2001:db8::1"), "2001:db8:0:0::/64");
  assert.equal(ipKey("::1"), "0:0:0:0::/64");
  assert.equal(ipKey("::ffff:203.0.113.9"), "203.0.113.9");
  assert.equal(ipKey(null), "unknown");
  const relay = makeRelay();
  assert.equal((await relay.create(sample, { ip: "2001:db8:1:2::1" })).status, 201);
  assert.deepEqual(outcome(await relay.create(sample, { ip: "2001:db8:1:2:ffff::2" })), [429, "concurrent_limit"]);
  assert.equal((await relay.create(sample, { ip: "2001:db8:1:3::1" })).status, 201);
  assert.ok(!JSON.stringify([...relay.storage.data]).includes("2001:db8"));
});

test("a create that GitHub fails costs neither the slot nor a daily submission", async () => {
  const relay = makeRelay({ SUBMISSIONS_PER_IP_PER_DAY: "1" });
  relay.gh.failOnce("POST", /\/releases$/, 403);
  assert.deepEqual(await relay.create(sample), { status: 502, body: { error: "github", status: 403 } });
  relay.gh.failOnce("POST", /assets\?name=files\.json/, 500);
  assert.equal((await relay.create(sample)).status, 502);
  assert.equal(relay.gh.releases.length, 0, "the half-made release is deleted");
  assert.equal((await relay.create(sample)).status, 201);
});

test("parts of the wrong length, and parts that do not exist, are refused", async () => {
  const relay = makeRelay({ MAX_PART_BYTES: "10" });
  const { body } = await relay.create(sample);
  const put = (file, part, length) => relay.put(body.id, file, part, new Uint8Array(length));
  assert.deepEqual(outcome(await put(0, 0, 11)), [413, "part_too_large"]);
  assert.deepEqual(outcome(await put(0, 0, 9)), [400, "wrong_length"]);
  assert.deepEqual(outcome(await put(0, 2, 10)), [413, "part_too_large"]); // the last part has 5
  assert.deepEqual(outcome(await put(0, 3, 5)), [404, "no_such_part"]);
  assert.deepEqual(outcome(await put(99, 0, 10)), [404, "no_such_part"]);
  const r = await relay.call("PUT", `/v1/submissions/${body.id}/files/0/parts/0`);
  assert.deepEqual(outcome(r), [400, "length_required"]);
  assert.ok(!relay.gh.calls.some((c) => c.includes("name=f000")), "nothing was uploaded");
});
