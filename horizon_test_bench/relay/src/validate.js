// Validates the body of a create request: { protocol: 1, submission: <corpus schema 1 or 2>, files: [...] }.
const KINDS = ["stationary", "moving"];
const FORMATS = ["jpg", "jpeg", "tif", "tiff", "png"];
const PRECISIONS = ["exact", "approximate"];
const ROLES = ["masked", "extra"];
const DIRS = ["frames", "frames-reduced", "masks", "auto-masks", "interaction"];
const SCHEMAS = [1, 2];
const BAND_METHOD = "combined-band";
const METHODS = [BAND_METHOD, "automatic"];
export const THUMBNAIL = "thumbnail.jpg";
export const MAX_STATIONARY_FRAMES = 48;
const MAX_TAGS = 30;
const MAX_TAG = 64;
const MAX_NOTES = 4000;
const MAX_TEXT = 500;
const MAX_NAME = 200;

class Invalid {
  constructor(status, error, message) {
    Object.assign(this, { status, error, message });
  }
}
const fail = (message, error = "invalid", status = 400) => {
  throw new Invalid(status, error, message);
};

const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const need = (ok, message) => ok || fail(message);
const text = (v, what, max = MAX_TEXT) =>
  need(typeof v === "string" && v.length > 0 && v.length <= max, `${what} must be a string of 1-${max} characters`);
const count = (v, what, min = 1) => need(Number.isSafeInteger(v) && v >= min, `${what} must be an integer >= ${min}`);
const oneOf = (v, list, what) => need(list.includes(v), `${what} must be one of ${list.join(", ")}`);

/** A single path component that is safe to create on any file system. */
export function safeName(name) {
  return (
    typeof name === "string" &&
    name.length > 0 &&
    name.length <= MAX_NAME &&
    !name.startsWith(".") &&
    !/[/\\\u0000-\u001f\u007f-\u009f]/.test(name)
  );
}

function safePath(path) {
  if (path === THUMBNAIL) return true;
  if (typeof path !== "string") return false;
  const slash = path.indexOf("/");
  return slash > 0 && DIRS.includes(path.slice(0, slash)) && safeName(path.slice(slash + 1));
}

export const partCount = (size, partSize) => Math.ceil(size / partSize);

function checkFiles(files, limits) {
  need(Array.isArray(files) && files.length > 0, "files must be a non-empty array");
  // Every file takes at least one part, so this also bounds the work below.
  if (files.length > limits.MAX_PARTS) fail(`more than ${limits.MAX_PARTS} files`, "too_many_parts", 413);
  const byPath = new Map();
  const folded = new Set();
  let total = 0;
  let parts = 0;
  for (const f of files) {
    need(isObject(f), "each file must be an object");
    need(safePath(f.path), `unsafe or unknown path: ${String(JSON.stringify(f.path)).slice(0, 120)}`);
    // The corpus lives on case-insensitive file systems too.
    const key = f.path.normalize("NFC").toLowerCase();
    need(!folded.has(key), `duplicate path: ${f.path}`);
    folded.add(key);
    count(f.size, `size of ${f.path}`);
    need(typeof f.sha256 === "string" && /^[0-9a-f]{64}$/.test(f.sha256),
      `sha256 of ${f.path} must be 64 lowercase hex digits`);
    if (f.size > limits.MAX_FILE_BYTES) fail(`${f.path} is over ${limits.MAX_FILE_BYTES} bytes`, "file_too_large", 413);
    total += f.size;
    parts += partCount(f.size, limits.MAX_PART_BYTES);
    byPath.set(f.path, f);
  }
  if (total > limits.MAX_SUBMISSION_BYTES)
    fail(`submission is over ${limits.MAX_SUBMISSION_BYTES} bytes`, "submission_too_large", 413);
  if (parts > limits.MAX_PARTS) fail(`submission needs over ${limits.MAX_PARTS} parts`, "too_many_parts", 413);
  const thumb = byPath.get(THUMBNAIL);
  need(thumb, `${THUMBNAIL} is required`);
  // One part, so that its asset is the whole picture.
  if (thumb.size > Math.min(limits.MAX_THUMBNAIL_BYTES, limits.MAX_PART_BYTES))
    fail(`${THUMBNAIL} is too large`, "file_too_large", 413);
  return byPath;
}

function checkSubmission(s, byPath) {
  const q = s.sequence;
  need(isObject(q), "sequence is required");
  text(q.name, "sequence.name");
  oneOf(q.kind, KINDS, "sequence.kind");
  count(q.frame_count, "sequence.frame_count");
  count(q.width, "sequence.width");
  count(q.height, "sequence.height");
  oneOf(q.bit_depth, [8, 16], "sequence.bit_depth");
  oneOf(q.format, FORMATS, "sequence.format");
  text(s.scene_group, "scene_group");
  text(s.licence, "licence", 2000);
  oneOf(s.precision, PRECISIONS, "precision");
  need(s.star_version == null || (typeof s.star_version === "string" && s.star_version.length <= 100),
    "star_version must be a short string or null");
  need(s.created === undefined || (typeof s.created === "string" && s.created.length <= 64),
    "created must be a short string");
  need(s.tags === undefined || (Array.isArray(s.tags) && s.tags.length <= MAX_TAGS), `at most ${MAX_TAGS} tags`);
  for (const t of s.tags ?? []) text(t, "each tag", MAX_TAG);
  need(s.notes === undefined || s.notes === null || (typeof s.notes === "string" && s.notes.length <= MAX_NOTES),
    `notes must be a string of at most ${MAX_NOTES} characters`);

  const used = new Set();
  const reference = (entry, dirs, what) => {
    need(isObject(entry) && typeof entry.file === "string" && dirs.some((d) => entry.file.startsWith(`${d}/`)),
      `${what}.file must be in ${dirs.map((d) => `${d}/`).join(" or ")}`);
    const f = byPath.get(entry.file);
    need(f, `${what}.file ${entry.file} is not in files`);
    need(entry.sha256 === f.sha256, `${what}.sha256 differs from files for ${entry.file}`);
    used.add(entry.file);
  };

  need(Array.isArray(s.frames) && s.frames.length > 0, "frames must be a non-empty array");
  if (q.kind === "stationary")
    need(s.frames.length <= MAX_STATIONARY_FRAMES, `a stationary submission has at most ${MAX_STATIONARY_FRAMES} frames`);
  const names = new Set();
  const frameFiles = new Set();
  const masked = new Set();
  for (const f of s.frames) {
    need(isObject(f), "each frame must be an object");
    need(safeName(f.name), "frame.name must be a plain file name");
    need(!names.has(f.name), `duplicate frame name: ${f.name}`);
    names.add(f.name);
    count(f.index, "frame.index", 0);
    oneOf(f.role, ROLES, "frame.role");
    // An extra sent only reduced exists only in frames-reduced/; frames/ holds originals.
    reference(f, f.role === "extra" ? ["frames", "frames-reduced"] : ["frames"], "frame");
    need(!frameFiles.has(f.file), `two frames use ${f.file}`);
    frameFiles.add(f.file);
    if (f.role === "masked") masked.add(f.name);
  }

  need(Array.isArray(s.masks) && s.masks.length > 0, "masks must be a non-empty array");
  if (q.kind === "stationary") need(s.masks.length === 1, "a stationary submission has exactly one mask");
  const maskFiles = new Set();
  const painted = new Set();
  for (const m of s.masks) {
    reference(m, ["masks"], "mask");
    need(!maskFiles.has(m.file), `two masks use ${m.file}`);
    maskFiles.add(m.file);
    if (q.kind === "stationary") {
      need(m.applies_to === "all", "a stationary mask applies_to all");
    } else {
      need(masked.has(m.applies_to), "a moving mask applies_to the name of a masked frame");
      need(!painted.has(m.applies_to), `two masks apply to ${m.applies_to}`);
      painted.add(m.applies_to);
    }
  }
  if (q.kind === "moving")
    need(masked.size > 0 && painted.size === masked.size, "a moving submission has one mask per masked frame");

  if (s.auto_mask !== undefined && s.auto_mask !== null) {
    need(Array.isArray(s.auto_mask) && s.auto_mask.length > 0, "auto_mask must be null or a non-empty array");
    const automatic = new Set();
    for (const m of s.auto_mask) {
      reference(m, ["auto-masks"], "auto_mask");
      need(!automatic.has(m.file), `two auto masks use ${m.file}`);
      automatic.add(m.file);
      if (q.kind === "stationary") need(m.applies_to === "all", "a stationary auto mask applies_to all");
      else need(masked.has(m.applies_to), "a moving auto mask applies_to the name of a masked frame");
    }
  }

  if (s.schema >= 2) checkInteraction(s.interaction, masked, reference);

  for (const path of byPath.keys()) {
    need(used.has(path) || path === THUMBNAIL || path.startsWith("frames-reduced/"),
      `${path} is not referenced by the submission`);
  }
}

/** Schema 2: what the user did in the painter, per masked frame; null when none was recorded. */
function checkInteraction(interaction, masked, reference) {
  if (interaction === null) return;
  need(Array.isArray(interaction) && interaction.length > 0, "interaction must be null or a non-empty array");
  const frames = new Set();
  const files = new Set();
  for (const r of interaction) {
    need(isObject(r), "each interaction record must be an object");
    need(masked.has(r.frame), "an interaction record names a masked frame");
    need(!frames.has(r.frame), `two interaction records are of ${r.frame}`);
    frames.add(r.frame);
    oneOf(r.method, METHODS, "interaction.method");
    text(r.star_version, "interaction.star_version", 100);
    const banded = r.method === BAND_METHOD;
    need(banded ? isObject(r.band) : r.band === null,
      `interaction.band must be ${banded ? "a file" : "null"} for method ${r.method}`);
    for (const [key, entry] of [...(banded ? [["band", r.band]] : []), ["first_mask", r.first_mask]]) {
      reference(entry, ["interaction"], `interaction.${key}`);
      need(!files.has(entry.file), `two interaction records use ${entry.file}`);
      files.add(entry.file);
    }
  }
}

/** Returns { submission, files }, or the problem as { status, error, message }. */
export function validateCreate(body, limits) {
  try {
    need(isObject(body), "body must be a JSON object");
    if (body.protocol !== 1) fail("unknown protocol version", "unknown_schema");
    need(isObject(body.submission), "submission is required");
    if (!SCHEMAS.includes(body.submission.schema)) fail("unknown submission schema", "unknown_schema");
    const byPath = checkFiles(body.files, limits);
    checkSubmission(body.submission, byPath);
    return {
      submission: body.submission,
      files: body.files.map(({ path, size, sha256 }) => ({ path, size, sha256 })),
    };
  } catch (e) {
    if (e instanceof Invalid) return { status: e.status, error: e.error, message: e.message };
    throw e;
  }
}
