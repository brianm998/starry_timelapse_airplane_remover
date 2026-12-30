// The protocol end to end against the fake GitHub: create, upload, resume, complete, abort.
import assert from "node:assert/strict";
import { test } from "node:test";
import { fenced } from "../src/issue.js";
import { makeRelay, makeSample, sha } from "./fakes.js";

const MINUTE = 60 * 1000;
const outcome = (r) => [r.status, r.body.error];
const sample = makeSample();

async function opened(vars = { MAX_PART_BYTES: "10" }, s = sample) {
  const relay = makeRelay(vars);
  const r = await relay.create(s);
  assert.equal(r.status, 201, JSON.stringify(r.body));
  const id = r.body.id;
  const path = `/v1/submissions/${id}`;
  return {
    relay, id, created: r.body,
    release: () => relay.gh.releases[0],
    status: () => relay.call("GET", `${path}/parts`),
    complete: () => relay.call("POST", `${path}/complete`),
    abort: () => relay.call("DELETE", path),
    chunk: (file, part) => s.contents[file].subarray(part * 10, (part + 1) * 10),
  };
}

test("create makes a draft release holding the submission and the file listing", async () => {
  const t = await opened();
  assert.match(t.id, /^[0-9a-f]{16}$/);
  assert.equal(t.created.part_size, 10);
  assert.deepEqual(t.created.files[0], { index: 0, path: "frames/image_1.tiff", size: 25, parts: 3 });
  assert.equal(t.release().tag_name, `incoming-${t.id}`);
  assert.equal(t.release().draft, true);
  const read = (name) => JSON.parse(t.relay.gh.asset(t.release().id, name).bytes);
  const submission = read("submission.json");
  assert.equal(submission.id, t.id);
  assert.equal(submission.source, "user-upload");
  assert.equal(submission.created, "2026-11-28T00:00:00.000Z");
  const listing = read("files.json");
  assert.deepEqual(listing.files[0].assets, ["f000.p0000", "f000.p0001", "f000.p0002"]);
  assert.deepEqual(listing.files.at(-1).assets, ["thumbnail.jpg"]);
});

test("the client cannot choose the id or the source", async () => {
  const s = makeSample();
  Object.assign(s.body.submission, { id: "p0-mine", source: "owner-import-p0" });
  const t = await opened(undefined, s);
  const submission = JSON.parse(t.relay.gh.asset(t.release().id, "submission.json").bytes);
  assert.deepEqual([submission.id, submission.source], [t.id, "user-upload"]);
});

test("precision and tags on masks are accepted and stored as sent", async () => {
  const s = makeSample({ kind: "moving" });
  Object.assign(s.body.submission, { schema: 2, interaction: null, precision: "approximate", tags: ["snow", "water"] });
  Object.assign(s.body.submission.masks[0], { precision: "exact", tags: ["snow"] });
  Object.assign(s.body.submission.masks[1], { precision: "approximate", tags: ["water"] });
  const t = await opened(undefined, s);
  const submission = JSON.parse(t.relay.gh.asset(t.release().id, "submission.json").bytes);
  assert.deepEqual(submission.masks.map((m) => [m.precision, m.tags]), [["exact", ["snow"]], ["approximate", ["water"]]]);
});

test("a full cycle stores every file, reassembling to its sha256", async () => {
  const t = await opened();
  await t.relay.uploadAll(t.id, sample);
  assert.equal((await t.complete()).status, 200);
  const listing = JSON.parse(t.relay.gh.asset(t.release().id, "files.json").bytes);
  for (const f of listing.files) {
    const bytes = Buffer.concat(f.assets.map((a) => t.relay.gh.asset(t.release().id, a).bytes));
    assert.equal(sha(bytes), f.sha256, f.path);
  }
  assert.equal(t.relay.gh.asset(t.release().id, "thumbnail.jpg").content_type, "image/jpeg");
  assert.equal(t.release().draft, true);
});

test("resume: a dropped part is listed missing, complete is refused, the retry is accepted", async () => {
  const t = await opened();
  await t.relay.put(t.id, 0, 0, t.chunk(0, 0));
  t.relay.gh.failOnce("POST", /name=f000\.p0001/, "throw");
  assert.deepEqual(await t.relay.put(t.id, 0, 1, t.chunk(0, 1)), { status: 502, body: { error: "github", status: 0 } });
  assert.deepEqual((await t.status()).body.files[0].received, [0]);
  const early = await t.complete();
  assert.deepEqual(outcome(early), [409, "incomplete"]);
  assert.deepEqual(early.body.missing[0], { file: 0, path: "frames/image_1.tiff", part: 1 });
  assert.equal(t.relay.gh.issues.length, 0);
  await t.relay.uploadAll(t.id, sample);
  assert.equal((await t.complete()).status, 200);
});

test("resume: a broken 'starter' asset is deleted before the retry", async () => {
  const t = await opened();
  t.relay.gh.failOnce("POST", /name=f000\.p0000/, 502);
  assert.equal((await t.relay.put(t.id, 0, 0, t.chunk(0, 0))).status, 502);
  t.release().assets.push({ id: 900, name: "f000.p0000", size: 4, state: "starter" });
  const r = await t.relay.put(t.id, 0, 0, t.chunk(0, 0));
  assert.equal(r.status, 200, JSON.stringify(r.body));
  const held = t.release().assets.filter((a) => a.name === "f000.p0000");
  assert.equal(held.length, 1);
  assert.deepEqual([held[0].state, held[0].size], ["uploaded", 10]);
});

test("resume: an asset that landed although the answer was lost is recorded, not sent again", async () => {
  const t = await opened();
  t.relay.gh.failOnce("POST", /name=f000\.p0000/, "throw");
  await t.relay.put(t.id, 0, 0, t.chunk(0, 0));
  t.release().assets.push({ id: 901, name: "f000.p0000", size: 10, state: "uploaded", bytes: t.chunk(0, 0) });
  const uploads = () => t.relay.gh.calls.filter((c) => c.startsWith("POST") && c.includes("f000.p0000")).length;
  const before = uploads();
  assert.deepEqual(await t.relay.put(t.id, 0, 0, t.chunk(0, 0)), { status: 200, body: { file: 0, part: 0, already: true } });
  assert.equal(uploads(), before);
});

test("resume: GitHub 422 deletes the broken asset and asks for a retry", async () => {
  const t = await opened();
  t.release().assets.push({ id: 902, name: "f000.p0000", size: 0, state: "starter" });
  const first = await t.relay.put(t.id, 0, 0, t.chunk(0, 0));
  assert.deepEqual(outcome(first), [409, "retry"]);
  assert.equal(t.relay.gh.asset(t.release().id, "f000.p0000"), undefined);
  assert.equal((await t.relay.put(t.id, 0, 0, t.chunk(0, 0))).status, 200);
});

test("a short asset is not recorded", async () => {
  const t = await opened();
  t.relay.gh.rules.push((m, u) =>
    u.includes("f000.p0000") ? new Response(JSON.stringify({ id: 903, size: 3, state: "uploaded" }), { status: 201 }) : undefined);
  assert.equal((await t.relay.put(t.id, 0, 0, t.chunk(0, 0))).status, 502);
  assert.deepEqual((await t.status()).body.files[0].received, []);
});

test("a recorded part is answered without touching GitHub", async () => {
  const t = await opened();
  await t.relay.put(t.id, 0, 0, t.chunk(0, 0));
  const calls = t.relay.gh.calls.length;
  assert.equal((await t.relay.put(t.id, 0, 0, t.chunk(0, 0))).body.already, true);
  assert.equal(t.relay.gh.calls.length, calls);
});

test("issue: title, label, metadata, notes, tags and thumbnail link", async () => {
  const s = makeSample({ kind: "moving", frames: 3, notes: "tree on the left", tags: ["aurora", "trees"] });
  s.body.submission.precision = "approximate";
  const t = await opened(undefined, s);
  await t.relay.uploadAll(t.id, s);
  const r = await t.complete();
  const [issue] = t.relay.gh.issues;
  assert.deepEqual(r, { status: 200, body: { id: t.id, issue: issue.number, url: issue.html_url } });
  assert.equal(issue.title, `Horizon submission ${t.id} (moving, 3 frames, approximate)`);
  assert.deepEqual(issue.labels, ["horizon-submission"]);
  const url = t.relay.gh.asset(t.release().id, "thumbnail.jpg").browser_download_url;
  for (const text of [
    `![overlay thumbnail](${url})`, `[thumbnail.jpg](${url})`, "kind: moving", "precision: approximate",
    "sequence: night", "scene_group: night", "frames in sequence: 300", "masks: 3", "size: 6000x4000",
    "bit_depth: 8", "star_version: 0.11.4", "licence: CC0", "```text\naurora\ntrees\n```",
    "```text\ntree on the left\n```", `incoming-${t.id}`,
  ])
    assert.ok(issue.body.includes(text), `missing ${text} in\n${issue.body}`);
});

test("issue: user text cannot escape its code fence", async () => {
  const hostile = "```\n@someone ![x](http://evil)\n`````\n# heading";
  assert.ok(fenced(hostile).startsWith("``````text\n"));
  assert.ok(fenced(hostile).endsWith("\n``````"));
  const s = makeSample({ notes: hostile, tags: ["````"] });
  s.body.submission.sequence.name = "a\n```\n@someone";
  const t = await opened(undefined, s);
  await t.relay.uploadAll(t.id, s);
  await t.complete();
  const { body } = t.relay.gh.issues[0];
  // Walk the fences as Markdown does; nothing hostile may be outside one.
  let open = null;
  const outside = [];
  for (const line of body.split("\n")) {
    const ticks = line.match(/^(`{3,})(.*)$/);
    if (!open && ticks) open = ticks[1];
    else if (open && ticks && ticks[1].length >= open.length && !ticks[2].trim()) open = null;
    else if (!open) outside.push(line);
  }
  assert.equal(open, null);
  assert.doesNotMatch(outside.join("\n"), /@someone|evil|^# heading/m);
});

test("repeating complete opens no second issue", async () => {
  const t = await opened();
  await t.relay.uploadAll(t.id, sample);
  const first = await t.complete();
  const again = await t.complete();
  assert.equal(again.status, 200);
  assert.deepEqual([again.body.issue, again.body.already], [first.body.issue, true]);
  assert.equal(t.relay.gh.issues.length, 1);
  assert.equal((await t.status()).body.state, "complete");
  assert.deepEqual(outcome(await t.relay.put(t.id, 0, 0, t.chunk(0, 0))), [409, "not_open"]);
  assert.deepEqual(outcome(await t.abort()), [409, "complete"]);
  assert.equal(t.relay.gh.releases.length, 1);
});

test("two completes at once open one issue", async () => {
  const t = await opened();
  await t.relay.uploadAll(t.id, sample);
  const results = await Promise.all([t.complete(), t.complete()]);
  assert.deepEqual(results.map((r) => r.status).sort(), [200, 409]);
  assert.equal(t.relay.gh.issues.length, 1);
});

test("complete can be retried after GitHub refused the issue", async () => {
  const t = await opened();
  await t.relay.uploadAll(t.id, sample);
  t.relay.gh.failOnce("POST", /\/issues$/, 429);
  assert.deepEqual(await t.complete(), { status: 502, body: { error: "github", status: 429 } });
  assert.equal((await t.complete()).status, 200);
  assert.equal(t.relay.gh.issues.length, 1);
});

test("a retry finds the issue a dead complete had opened", async () => {
  const t = await opened();
  await t.relay.uploadAll(t.id, sample);
  // The call opens the issue and then dies before saying so.
  const begun = await t.relay.registry.beginComplete(t.id);
  assert.equal(begun.retry, false);
  t.relay.gh.issues.push({ number: 77, title: `Horizon submission ${t.id} (stationary, 2 frames, exact)`, html_url: "u" });
  assert.deepEqual(outcome(await t.complete()), [409, "completing"]);
  t.relay.clock.time += 5 * MINUTE;
  assert.deepEqual((await t.complete()).body, { id: t.id, issue: 77, url: "u" });
  assert.equal(t.relay.gh.issues.length, 1);
});

test("abort deletes the release, frees the slot and can be repeated", async () => {
  const t = await opened();
  await t.relay.put(t.id, 0, 0, t.chunk(0, 0));
  t.relay.gh.failOnce("DELETE", /\/releases\/\d+$/, 500);
  assert.equal((await t.abort()).status, 502);
  assert.deepEqual(outcome(await t.relay.put(t.id, 0, 1, t.chunk(0, 1))), [409, "not_open"]);
  assert.deepEqual(await t.abort(), { status: 200, body: { id: t.id, state: "aborted" } });
  assert.equal(t.relay.gh.releases.length, 0);
  assert.equal((await t.abort()).status, 200);
  assert.deepEqual(outcome(await t.status()), [410, "aborted"]);
  assert.equal((await t.relay.create(sample)).status, 201);
});

test("abort keeps the release of an issue a failed complete did open", async () => {
  const t = await opened();
  await t.relay.uploadAll(t.id, sample);
  t.relay.gh.failOnce("POST", /\/issues$/, "throw");
  await t.complete();
  t.relay.gh.issues.push({ number: 5, title: `Horizon submission ${t.id} (x)`, html_url: "u" });
  assert.deepEqual(outcome(await t.abort()), [409, "complete"]);
  assert.equal(t.relay.gh.releases.length, 1);
});

test("after 24 h an incomplete submission is gone to the client", async () => {
  const t = await opened();
  t.relay.clock.time += 24 * 60 * MINUTE;
  assert.deepEqual(outcome(await t.relay.put(t.id, 0, 0, t.chunk(0, 0))), [410, "expired"]);
  assert.deepEqual(outcome(await t.status()), [410, "expired"]);
  assert.deepEqual(outcome(await t.complete()), [410, "expired"]);
});

test("unknown routes and ids", async () => {
  const relay = makeRelay();
  const get = (path, method = "GET") => relay.call(method, path);
  assert.equal((await get("/")).status, 404);
  assert.equal((await get("/v1/submissions")).status, 404);
  assert.deepEqual(outcome(await get("/v1/submissions/xyz/parts")), [400, "bad_id"]);
  assert.deepEqual(outcome(await get("/v1/submissions/0123456789abcdef/parts")), [404, "not_found"]);
  assert.deepEqual(outcome(await get("/v1/submissions/0123456789abcdef/complete", "POST")), [404, "not_found"]);
  assert.equal((await get("/v1/submissions/0123456789abcdef/nothing")).status, 404);
});

test("a submission with hundreds of parts completes and clears its part records", async () => {
  const s = makeSample({ frames: 3, frameBytes: 1000 });
  const t = await opened({ MAX_PART_BYTES: "10" }, s);
  await t.relay.uploadAll(t.id, s);
  assert.equal((await t.complete()).status, 200);
  assert.equal((await t.relay.storage.list({ prefix: "part:" })).size, 0);
});
