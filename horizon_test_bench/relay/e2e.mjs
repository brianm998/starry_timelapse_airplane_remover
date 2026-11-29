#!/usr/bin/env node
// End-to-end check of a deployed dev relay (task #1411, A1 and A2).
//
//   RELAY_URL=https://star-horizon-relay-dev.<subdomain>.workers.dev \
//   GITHUB_TOKEN=... GITHUB_OWNER=... node e2e.mjs
//
// A1: create, upload, complete; then read the draft release and the issue back from GitHub.
// A2: cut a PUT off mid-body, see the part reported missing, send it again, complete.
// Everything it makes is deleted (releases) or closed (issues). The token is never printed.
import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import http from "node:http";
import https from "node:https";
import { setTimeout as sleep } from "node:timers/promises";

const { RELAY_URL, GITHUB_TOKEN, GITHUB_OWNER, REPO = "star-horizon-test-data" } = process.env;
for (const name of ["RELAY_URL", "GITHUB_TOKEN", "GITHUB_OWNER"]) {
  if (!process.env[name]) {
    console.error(`e2e: ${name} is not set`);
    process.exit(2);
  }
}
const relay = RELAY_URL.replace(/\/$/, "");
const sha = (bytes) => createHash("sha256").update(bytes).digest("hex");
/** Larger parts would mean this was pointed at the production Worker. */
const MAX_TEST_PART = 8 * 1024 * 1024;
// A 1x1 grey JPEG.
const THUMBNAIL = Buffer.from(
  "/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////" +
    "////////////////////wgALCAABAAEBAREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA=",
  "base64",
);

async function call(method, path, body) {
  const r = await fetch(`${relay}${path}`, {
    method,
    body: body === undefined || Buffer.isBuffer(body) ? body : JSON.stringify(body),
  });
  const text = await r.text();
  try {
    return { status: r.status, body: JSON.parse(text) };
  } catch {
    return { status: r.status, body: text.slice(0, 200) };
  }
}

async function gh(path, init = {}) {
  const r = await fetch(`https://api.github.com/repos/${GITHUB_OWNER}/${REPO}${path}`, {
    ...init,
    headers: {
      authorization: `Bearer ${GITHUB_TOKEN}`,
      accept: "application/vnd.github+json",
      "user-agent": "upload-relay-e2e",
      ...init.headers,
    },
  });
  if (!r.ok) throw new Error(`GitHub ${init.method ?? "GET"} ${path}: ${r.status}`);
  return r.status === 204 ? null : init.raw ? Buffer.from(await r.arrayBuffer()) : r.json();
}

async function pages(path) {
  const out = [];
  for (let page = 1; ; page++) {
    const list = await gh(`${path}?per_page=100&page=${page}`);
    out.push(...list);
    if (list.length < 100) return out;
  }
}

const findRelease = async (id) => (await pages("/releases")).find((r) => r.tag_name === `incoming-${id}`);

/** Starts a PUT, sends half of the body, then cuts the connection. */
function droppedPut(url, bytes) {
  return new Promise((resolve) => {
    const send = new URL(url).protocol === "http:" ? http.request : https.request;
    const request = send(url, { method: "PUT", headers: { "content-length": bytes.length } });
    request.on("error", () => {});
    request.on("response", (r) => r.resume());
    request.on("close", resolve);
    request.write(bytes.subarray(0, bytes.length >> 1), () => setTimeout(() => request.destroy(), 2000));
  });
}

function makeSubmission(label, sizes) {
  const contents = [];
  const files = [];
  const add = (path, bytes) => {
    contents.push(bytes);
    files.push({ path, size: bytes.length, sha256: sha(bytes) });
    return { file: path, sha256: files.at(-1).sha256 };
  };
  const frames = sizes.map((size, i) => {
    const name = `image_000${i + 1}.tiff`;
    return { name, index: i, role: i ? "extra" : "masked", ...add(`frames/${name}`, randomBytes(size)) };
  });
  const mask = { ...add("masks/sky.tiff", randomBytes(2000)), applies_to: "all", painted_on: frames[0].name };
  add("thumbnail.jpg", THUMBNAIL);
  const submission = {
    schema: 1,
    star_version: null,
    licence: "test data, not for the corpus",
    sequence: { name: label, kind: "stationary", frame_count: 10, width: 100, height: 100, bit_depth: 8, format: "tiff" },
    scene_group: "relay-e2e",
    precision: "exact",
    frames,
    masks: [mask],
    auto_mask: null,
    tags: ["e2e"],
    notes: "Automatic relay check; safe to delete.",
  };
  return { body: { protocol: 1, submission, files }, contents };
}

const made = [];

async function create(label, sizesInParts) {
  // The part size is the relay's to say, so ask with a throwaway submission first.
  const probe = await call("POST", "/v1/submissions", makeSubmission(label, [10]).body);
  assert.equal(probe.status, 201, JSON.stringify(probe.body));
  const partSize = probe.body.part_size;
  assert.equal((await call("DELETE", `/v1/submissions/${probe.body.id}`)).status, 200);
  assert.ok(partSize <= MAX_TEST_PART, `part size ${partSize}: use the dev Worker (wrangler deploy --env dev)`);

  const sample = makeSubmission(label, sizesInParts.map((n) => Math.round(n * partSize)));
  const r = await call("POST", "/v1/submissions", sample.body);
  assert.equal(r.status, 201, JSON.stringify(r.body));
  const entry = { id: r.body.id };
  made.push(entry);
  console.log(`${label}: created ${entry.id}, part_size ${partSize}`);
  const parts = r.body.files.flatMap((f) =>
    Array.from({ length: f.parts }, (_, part) => ({
      file: f.index,
      part,
      path: `/v1/submissions/${entry.id}/files/${f.index}/parts/${part}`,
      bytes: sample.contents[f.index].subarray(part * partSize, (part + 1) * partSize),
    })),
  );
  return { entry, sample, parts };
}

async function upload(part) {
  for (let attempt = 1; attempt <= 6; attempt++) {
    const r = await call("PUT", part.path, part.bytes);
    console.log(`  PUT file ${part.file} part ${part.part} (${part.bytes.length} B): ${r.status} ${JSON.stringify(r.body)}`);
    if (r.status === 200) return;
    assert.ok(r.status === 409 || r.status === 502, "only 409 and 502 are worth a retry");
    await sleep(5000);
  }
  assert.fail(`file ${part.file} part ${part.part} never uploaded`);
}

async function completeAndVerify({ entry, sample }) {
  const done = await call("POST", `/v1/submissions/${entry.id}/complete`);
  console.log(`  complete: ${done.status} issue #${done.body.issue}`);
  assert.equal(done.status, 200, JSON.stringify(done.body));
  entry.issue = done.body.issue;
  const again = await call("POST", `/v1/submissions/${entry.id}/complete`);
  assert.deepEqual([again.status, again.body.issue], [200, entry.issue], "repeating complete");

  const release = await findRelease(entry.id);
  assert.ok(release, "the draft release exists");
  assert.equal(release.draft, true);
  const assets = new Map((await pages(`/releases/${release.id}/assets`)).map((a) => [a.name, a]));
  const read = (name) =>
    gh(`/releases/assets/${assets.get(name).id}`, { raw: true, headers: { accept: "application/octet-stream" } });
  const listing = JSON.parse(await read("files.json"));
  assert.equal(JSON.parse(await read("submission.json")).id, entry.id);
  assert.equal(listing.files.length, sample.body.files.length);
  for (const f of listing.files) {
    const chunks = [];
    for (const name of f.assets) chunks.push(await read(name));
    const got = sha(Buffer.concat(chunks));
    console.log(`  ${f.path}: ${f.size} B in ${f.assets.length} asset(s), sha256 ${got === f.sha256 ? "matches" : "DIFFERS"}`);
    assert.equal(got, sample.body.files[f.index].sha256);
  }
  assert.equal(assets.size, 2 + listing.files.reduce((n, f) => n + f.assets.length, 0), "no stray assets");
  console.log(`  draft release ${release.tag_name}: ${[...assets.keys()].sort().join(" ")}`);

  const issue = await gh(`/issues/${entry.issue}`);
  console.log(`  issue #${issue.number}: "${issue.title}" labels ${issue.labels.map((l) => l.name).join(",")}`);
  assert.equal(issue.title, `Horizon submission ${entry.id} (stationary, ${sample.body.submission.frames.length} frames, exact)`);
  assert.ok(issue.labels.some((l) => l.name === "horizon-submission"));
  assert.ok(issue.body.includes(assets.get("thumbnail.jpg").browser_download_url), "thumbnail linked");
}

async function a1() {
  const t = await create("A1", [2.5, 0.5]);
  for (const part of t.parts) await upload(part);
  await completeAndVerify(t);
  console.log("A1 ok");
}

async function a2() {
  const t = await create("A2", [2.5]);
  const [first, dropped, ...rest] = t.parts;
  await upload(first);
  await droppedPut(`${relay}${dropped.path}`, dropped.bytes);
  console.log(`  dropped file ${dropped.file} part ${dropped.part} after ${dropped.bytes.length >> 1} B`);
  await sleep(5000);
  for (const part of rest) await upload(part);
  const status = await call("GET", `/v1/submissions/${t.entry.id}/parts`);
  console.log(`  GET parts: file 0 received ${JSON.stringify(status.body.files[0].received)} of ${status.body.files[0].parts}`);
  assert.ok(!status.body.files[0].received.includes(dropped.part), "the dropped part is missing");
  const early = await call("POST", `/v1/submissions/${t.entry.id}/complete`);
  console.log(`  early complete: ${early.status} ${JSON.stringify(early.body)}`);
  assert.deepEqual([early.status, early.body.error], [409, "incomplete"]);
  const left = (await pages(`/releases/${(await findRelease(t.entry.id)).id}/assets`)).filter((a) => a.name === "f000.p0001");
  console.log(`  asset left by the drop: ${left.map((a) => `${a.state} ${a.size} B`).join(", ") || "none"}`);
  await upload(dropped);
  await completeAndVerify(t);
  console.log("A2 ok");
}

async function tidy() {
  for (const { id, issue } of made) {
    try {
      if (!issue) await call("DELETE", `/v1/submissions/${id}`);
      const release = await findRelease(id);
      if (release) await gh(`/releases/${release.id}`, { method: "DELETE" });
      if (issue) await gh(`/issues/${issue}`, { method: "PATCH", body: JSON.stringify({ state: "closed" }) });
      console.log(`tidied ${id}${issue ? `, closed issue #${issue}` : ""}`);
    } catch (e) {
      console.error(`could NOT tidy ${id}: ${e.message}; look for incoming-${id} by hand`);
      process.exitCode = 1;
    }
  }
}

try {
  await a1();
  await a2();
} finally {
  await tidy();
}
