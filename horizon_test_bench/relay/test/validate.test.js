import assert from "node:assert/strict";
import { test } from "node:test";
import { DEFAULT_LIMITS, limitsFrom } from "../src/limits.js";
import { validateCreate } from "../src/validate.js";
import { makeRelay, makeSample } from "./fakes.js";

const limits = limitsFrom();
const check = (change, options) => {
  const { body } = makeSample(options);
  change?.(body, body.submission);
  return validateCreate(body, limits);
};
const refused = (change, status, error, options) => {
  const r = check(change, options);
  assert.deepEqual([r.status, r.error], [status, error], r.message);
};
/** Sets the size of file `i`. */
const size = (i, n) => (b) => (b.files[i].size = n);

test("the documented limits", () => {
  assert.equal(DEFAULT_LIMITS.MAX_FILE_BYTES, 2e9);
  assert.equal(DEFAULT_LIMITS.MAX_SUBMISSION_BYTES, 20e9);
  assert.equal(DEFAULT_LIMITS.SUBMISSIONS_PER_IP_PER_DAY, 3);
  assert.equal(DEFAULT_LIMITS.OPEN_PER_IP, 1);
  assert.equal(DEFAULT_LIMITS.MAX_PART_BYTES, 90 * 1024 * 1024);
  assert.equal(limitsFrom({ MAX_PART_BYTES: "1048576" }).MAX_PART_BYTES, 1048576);
  assert.equal(limitsFrom({ MAX_PART_BYTES: "junk" }).MAX_PART_BYTES, DEFAULT_LIMITS.MAX_PART_BYTES);
});

test("valid stationary and moving submissions pass", () => {
  assert.equal(check().error, undefined);
  assert.equal(check(null, { kind: "moving", frames: 3 }).error, undefined);
  assert.equal(check(null, { frames: 48 }).error, undefined);
});

test("a file over 2 GB is refused, one of exactly 2 GB is not", () => {
  assert.equal(check(size(0, 2e9)).error, undefined);
  refused(size(0, 2e9 + 1), 413, "file_too_large");
});

test("a submission over 20 GB is refused", () => {
  const ten = (extra) => (b) => {
    const others = b.files.slice(10).reduce((n, f) => n + f.size, 0);
    for (let i = 0; i < 10; i++) b.files[i].size = 2e9;
    b.files[9].size = 2e9 - others + extra;
  };
  const options = { frames: 12 };
  assert.equal(check(ten(0), options).error, undefined);
  refused(ten(1), 413, "submission_too_large", options);
});

test("more parts than a release can hold are refused", () => {
  const r = validateCreate(makeSample().body, limitsFrom({ MAX_PART_BYTES: "8", MAX_PARTS: "9" }));
  assert.deepEqual([r.status, r.error], [413, "too_many_parts"]);
});

test("an oversize thumbnail is refused, a missing one too", () => {
  refused((b) => (b.files.at(-1).size = 1e6 + 1), 413, "file_too_large");
  refused((b) => b.files.pop(), 400, "invalid");
});

test("unknown protocol or schema", () => {
  refused((b) => (b.protocol = 2), 400, "unknown_schema");
  refused((b) => delete b.protocol, 400, "unknown_schema");
  refused((b, s) => (s.schema = 3), 400, "unknown_schema");
  refused((b, s) => delete s.schema, 400, "unknown_schema");
});

test("bad metadata is refused", () => {
  for (const change of [
    (b, s) => delete s.sequence,
    (b, s) => (s.sequence.kind = "orbiting"),
    (b, s) => (s.sequence.bit_depth = 12),
    (b, s) => (s.sequence.format = "exr"),
    (b, s) => (s.sequence.width = 0),
    (b, s) => delete s.sequence.name,
    (b, s) => delete s.scene_group,
    (b, s) => delete s.licence,
    (b, s) => (s.precision = null),
    (b, s) => (s.tags = Array(31).fill("t")),
    (b, s) => (s.tags = [7]),
    (b, s) => (s.notes = "n".repeat(4001)),
    (b, s) => (s.frames = []),
    (b, s) => (s.frames[0].role = "painted"),
    (b, s) => (s.frames[0].index = -1),
    (b, s) => (s.frames[1].name = s.frames[0].name),
    (b, s) => (s.frames[0].sha256 = "0".repeat(64)),
    (b, s) => (s.frames[0].file = "frames/absent.tiff"),
    (b, s) => (s.masks = []),
    (b, s) => (s.masks[0].applies_to = s.frames[0].name),
    (b, s) => (s.auto_mask = [{ file: "frames/image_1.tiff", sha256: b.files[0].sha256, applies_to: "all" }]),
    (b, s) => (s.auto_mask = []),
    (b, s) => (s.auto_mask = { file: "auto-masks/reference.tif", sha256: "a".repeat(64) }),
    (b) => (b.files[0].sha256 = "xyz"),
    (b) => (b.files[0].size = 0),
    (b) => (b.files[0].size = 1.5),
    (b) => b.files.push({ ...b.files[0] }),
    (b) => b.files.push({ ...b.files[0], path: "masks/unreferenced.tiff" }),
    (b) => (b.files = []),
  ])
    refused(change, 400, "invalid");
});

test("stationary and moving mask rules", () => {
  refused(null, 400, "invalid", { frames: 49 });
  const moving = { kind: "moving" };
  refused((b, s) => (s.masks[1].applies_to = s.masks[0].applies_to), 400, "invalid", moving);
  // A masked frame left without its mask.
  refused((b, s) => {
    const { file } = s.masks.pop();
    b.files = b.files.filter((f) => f.path !== file);
  }, 400, "invalid", moving);
});

test("an auto mask and reduced frames are accepted", () => {
  const r = check((b, s) => {
    b.files.push({ path: "auto-masks/reference.tif", size: 5, sha256: "a".repeat(64) });
    b.files.push({ path: "frames-reduced/image_1.tiff", size: 5, sha256: "b".repeat(64) });
    s.auto_mask = [{ file: "auto-masks/reference.tif", sha256: "a".repeat(64), applies_to: "all" }];
  });
  assert.equal(r.error, undefined, r.message);
});

/** Moves frame `i` of the sample to frames-reduced/, as the packager does for a reduced-only extra. */
const reducedOnly = (i) => (b, s) => {
  const frame = s.frames[i];
  const file = b.files.find((f) => f.path === frame.file);
  frame.file = file.path = `frames-reduced/${frame.name}`;
};

test("an extra frame may be sent only reduced, a masked one may not", () => {
  const sample = makeSample();
  const extra = sample.body.submission.frames.findIndex((f) => f.role === "extra");
  const masked = sample.body.submission.frames.findIndex((f) => f.role === "masked");
  assert.ok(extra >= 0 && masked >= 0);
  const r = check(reducedOnly(extra));
  assert.equal(r.error, undefined, r.message);
  refused(reducedOnly(masked), 400, "invalid");
});

test("a moving auto mask applies to a masked frame", () => {
  const add = (appliesTo) => (b, s) => {
    b.files.push({ path: "auto-masks/a.tif", size: 5, sha256: "a".repeat(64) });
    s.auto_mask = [{ file: "auto-masks/a.tif", sha256: "a".repeat(64), applies_to: appliesTo(s) }];
  };
  const moving = { kind: "moving" };
  assert.equal(check(add((s) => s.masks[0].applies_to), moving).error, undefined);
  refused(add(() => "all"), 400, "invalid", moving);
});

test("unsafe paths are refused", () => {
  for (const path of [
    "../frames/a", "frames/../a", "frames/a/b", "frames/", "frames/.hidden", "frames\\a", "frames/a\\b",
    "frames/a\nb", "frames/a\u0000", "/frames/a", "other/a", "submission.json", "files.json", "thumbnail.png",
    `frames/${"a".repeat(201)}`, 5, null,
  ])
    refused((b) => b.files.push({ path, size: 1, sha256: "c".repeat(64) }), 400, "invalid");
  // Case alone does not make a second file.
  refused((b) => b.files.push({ ...b.files[0], path: "frames/IMAGE_1.tiff" }), 400, "invalid");
});

test("the route answers with the validator's status, and refuses a huge or broken body", async () => {
  const relay = makeRelay({ MAX_BODY_BYTES: "4000" });
  const sample = makeSample();
  sample.body.submission.schema = 9;
  let r = await relay.create(sample);
  assert.deepEqual([r.status, r.body.error], [400, "unknown_schema"]);
  r = await relay.call("POST", "/v1/submissions", { body: "{" });
  assert.deepEqual([r.status, r.body.error], [400, "bad_json"]);
  r = await relay.call("POST", "/v1/submissions", { body: " ".repeat(4001) });
  assert.deepEqual([r.status, r.body.error], [413, "body_too_large"]);
  // A lying Content-Length does not get a larger body in.
  r = await relay.call("POST", "/v1/submissions", { body: " ".repeat(4001), headers: { "content-length": "10" } });
  assert.deepEqual([r.status, r.body.error], [413, "body_too_large"]);
  assert.equal(relay.gh.calls.length, 0);
});

/** Makes the sample schema 2, with a banded record of its first masked frame. */
const withInteraction = (b, s) => {
  s.schema = 2;
  const add = (path, digit) => {
    b.files.push({ path, size: 5, sha256: digit.repeat(64) });
    return { file: path, sha256: digit.repeat(64) };
  };
  s.interaction = [{
    frame: s.frames[0].name,
    method: "combined-band",
    star_version: "0.12.7",
    band: add("interaction/image_1-band.tif", "c"),
    first_mask: add("interaction/image_1-first.tif", "d"),
  }];
};

test("schema 2 takes an interaction record, or null", () => {
  assert.equal(check(withInteraction).error, undefined, check(withInteraction).message);
  assert.equal(check((b, s) => Object.assign(s, { schema: 2, interaction: null })).error, undefined);
  const seeded = check((b, s) => {
    withInteraction(b, s);
    s.interaction[0].method = "automatic";
    s.interaction[0].band = null;
    b.files = b.files.filter((f) => !f.path.endsWith("-band.tif"));
  });
  assert.equal(seeded.error, undefined, seeded.message);
});

test("a malformed interaction record is refused", () => {
  const first = (change) => (b, s) => {
    withInteraction(b, s);
    change(s.interaction[0], s, b);
  };
  for (const change of [
    (b, s) => (s.schema = 2),
    first((r, s) => (s.interaction = [])),
    first((r, s) => (s.interaction = r)),
    first((r, s) => (s.interaction = [null])),
    first((r, s) => (r.frame = s.frames[1].name)),
    first((r) => (r.frame = "zz.tiff")),
    first((r, s) => s.interaction.push({ ...r })),
    first((r) => (r.method = "guess")),
    first((r) => delete r.star_version),
    first((r) => (r.star_version = "v".repeat(101))),
    first((r) => delete r.band),
    first((r) => (r.band = null)),
    first((r) => (r.method = "automatic")),
    first((r) => delete r.first_mask),
    first((r) => (r.first_mask = r.band)),
    first((r) => (r.first_mask.sha256 = "0".repeat(64))),
    first((r) => (r.first_mask.file = "interaction/absent.tif")),
    first((r, s) => (r.first_mask = { file: s.masks[0].file, sha256: s.masks[0].sha256 })),
    // schema 1 knows no interaction files
    first((r, s) => (s.schema = 1)),
  ])
    refused(change, 400, "invalid");
});
