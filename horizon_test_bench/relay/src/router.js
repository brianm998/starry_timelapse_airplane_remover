// Protocol v1 (PROTOCOL.md). Takes its environment as an argument, so the tests run it under Node.
import { github, GitHubError, HELP_LABEL } from "./github.js";
import { helpIssueBody, helpLogComment, helpIssueTitle, validateHelp } from "./help.js";
import { issueBody, issueTitle } from "./issue.js";
import { limitsFrom } from "./limits.js";
import { partCount, THUMBNAIL, validateCreate } from "./validate.js";

const json = (o, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json" } });
/** A registry or validator problem, `{ status, error, ... }`, as a response. */
const problem = ({ status, ...body }) => json(body, status);

export const assetName = (file, part) => `f${String(file).padStart(3, "0")}.p${String(part).padStart(4, "0")}`;

/** The unit the per-IP limits count: an IPv4 address, or the /64 of an IPv6 one. */
export function ipKey(ip) {
  if (!ip) return "unknown";
  if (!ip.includes(":")) return ip;
  const mapped = ip.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/i);
  if (mapped) return mapped[1];
  const [head, tail] = ip.split("::");
  const groups = head ? head.split(":") : [];
  if (tail !== undefined) {
    const end = tail ? tail.split(":") : [];
    while (groups.length + end.length < 8) groups.push("0");
    groups.push(...end);
  }
  return `${groups.slice(0, 4).map((g) => parseInt(g, 16).toString(16)).join(":")}::/64`;
}

const hex = (bytes) => [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");

async function hashIp(env, ip) {
  const salted = `${env.IP_SALT || env.GITHUB_TOKEN}|${ipKey(ip)}`;
  return hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(salted)));
}

/** The body as text, or null once it passes `max` bytes (whatever Content-Length claims). */
async function readText(request, max) {
  if (Number(request.headers.get("content-length")) > max) return null;
  if (!request.body) return "";
  const decoder = new TextDecoder();
  let text = "";
  let size = 0;
  for await (const chunk of request.body) {
    size += chunk.byteLength;
    if (size > max) return null;
    text += decoder.decode(chunk, { stream: true });
  }
  return text + decoder.decode();
}

async function create(request, { env, registry, gh, limits, now }) {
  const raw = await readText(request, limits.MAX_BODY_BYTES);
  if (raw === null) return json({ error: "body_too_large" }, 413);
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return json({ error: "bad_json" }, 400);
  }
  const valid = validateCreate(body, limits);
  if (valid.error) return problem(valid);

  const id = hex(crypto.getRandomValues(new Uint8Array(8)));
  const submission = {
    ...valid.submission,
    id,
    source: "user-upload",
    created: valid.submission.created ?? new Date(now()).toISOString(),
    auto_mask: valid.submission.auto_mask ?? null,
  };
  const ipHash = await hashIp(env, request.headers.get("cf-connecting-ip"));
  const reserved = await registry.reserve({ id, ipHash, files: valid.files, submission });
  if (reserved.error) return problem(reserved);

  const partSize = limits.MAX_PART_BYTES;
  const files = valid.files.map((f, index) => ({ index, ...f, parts: partCount(f.size, partSize) }));
  const listing = {
    protocol: 1,
    id,
    part_size: partSize,
    files: files.map((f) => ({
      ...f,
      assets: Array.from({ length: f.parts }, (_, n) => (f.path === THUMBNAIL ? THUMBNAIL : assetName(f.index, n))),
    })),
  };
  let releaseId;
  try {
    releaseId = (await gh.createRelease(id)).id;
    await registry.setRelease(id, releaseId);
    for (const [name, document] of [["submission.json", submission], ["files.json", listing]]) {
      const bytes = new TextEncoder().encode(`${JSON.stringify(document, null, 2)}\n`);
      const r = await gh.uploadAsset(releaseId, name, bytes, bytes.length, "application/json");
      if (!r.ok) throw new GitHubError(r.status);
    }
    const opened = await registry.opened(id);
    if (opened.error) return problem(opened);
  } catch (e) {
    let gone = false;
    try {
      if (releaseId !== undefined) {
        await gh.deleteRelease(releaseId);
        gone = true;
      } else {
        // A refusal made nothing. Without an answer it may have: leave the cron to look.
        gone = e instanceof GitHubError && e.status >= 400 && e.status < 500;
      }
    } catch {
      // The cron deletes it.
    }
    await registry.createFailed(id, gone);
    throw e;
  }
  return json(
    { id, part_size: partSize, files: files.map(({ index, path, size, parts }) => ({ index, path, size, parts })) },
    201,
  );
}

async function help(request, { env, registry, limits, fetch }) {
  if (!env.HELP_REPO) return json({ error: "help_disabled" }, 503);
  const raw = await readText(request, limits.MAX_HELP_BODY_BYTES);
  if (raw === null) return json({ error: "body_too_large" }, 413);
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return json({ error: "bad_json" }, 400);
  }
  const valid = validateHelp(body, limits);
  if (valid.error) return problem(valid);
  const ipHash = await hashIp(env, request.headers.get("cf-connecting-ip"));
  const reserved = await registry.reserveHelp(ipHash);
  if (reserved.error) return problem(reserved);
  const gh = github({ ...env, REPO: env.HELP_REPO }, fetch);
  const made = await gh.createIssue(helpIssueTitle(valid.help), helpIssueBody(valid.help), [HELP_LABEL]);
  const answer = { number: made.number, url: made.html_url };
  if (valid.help.logs.length === 0) return json(answer);
  // The issue exists now: a failure below is reported without undoing it.
  try {
    const release = await github(env, fetch).createHelpRelease(made.number);
    const id = hex(crypto.getRandomValues(new Uint8Array(8)));
    const token = hex(crypto.getRandomValues(new Uint8Array(16)));
    const logs = valid.help.logs.map(({ name, size }) => ({ name, size }));
    await registry.createHelpLogs({ id, issue: made.number, release: release.id, releaseUrl: release.html_url, logs, token });
    answer.upload = { id, token };
  } catch (e) {
    console.error(e?.stack ?? String(e));
    answer.logs_error = "release_failed";
  }
  return json(answer);
}

async function putHelpLog(request, { env, registry, fetch }, id, index) {
  const token = request.headers.get("x-help-token") ?? "";
  const length = Number(request.headers.get("content-length") ?? NaN);
  if (!Number.isSafeInteger(length)) return json({ error: "length_required" }, 400);
  const begun = await registry.beginHelpLog(id, index, token, length);
  if (begun.error) return problem(begun);
  let ok = false;
  let ended;
  try {
    // Streamed straight through, as putPart does.
    const r = await github(env, fetch).uploadAsset(begun.release, begun.name, request.body, begun.size, "application/gzip");
    if (!r.ok) throw new GitHubError(r.status);
    const asset = await r.json();
    if (!good(asset, begun.size)) {
      await github(env, fetch).deleteAsset(asset.id);
      throw new GitHubError(r.status);
    }
    ok = true;
  } finally {
    ended = await registry.endHelpLog(id, index, ok);
  }
  if (ended.last) await commentOnHelp(env, fetch, registry, ended.rec);
  return json({ index, name: begun.name });
}

/** The public comment: the count and the private release link, no log content. Failures are left to the cron. */
export async function commentOnHelp(env, fetch, registry, rec) {
  await github({ ...env, REPO: env.HELP_REPO }, fetch).commentIssue(rec.issue, helpLogComment(rec));
  await registry.helpCommented(rec.id);
}

const good = (asset, size) => asset?.state === "uploaded" && asset.size === size;

async function putPart(request, { registry, gh }, id, file, part) {
  const length = Number(request.headers.get("content-length") ?? NaN);
  if (!Number.isSafeInteger(length)) return json({ error: "length_required" }, 400);
  const begun = await registry.beginPart(id, file, part, length);
  if (begun.error) return problem(begun);
  const { releaseId, expectedSize, previous, thumbnail } = begun;
  if (previous?.done) return json({ file, part, already: true });
  const name = thumbnail ? THUMBNAIL : assetName(file, part);

  const record = async (asset, extra = {}) => {
    const r = await registry.recordPart(id, file, part, { assetId: asset.id, url: asset.browser_download_url });
    return r.error ? problem(r) : json({ file, part, ...extra });
  };

  if (previous) {
    // An earlier attempt may have landed, or left a broken asset holding the name.
    const old = await gh.findAsset(releaseId, name);
    if (good(old, expectedSize)) return record(old, { already: true });
    if (old) await gh.deleteAsset(old.id);
  }

  const type = thumbnail ? "image/jpeg" : "application/octet-stream";
  // The body goes straight through: buffering or hashing it would cost the CPU the free plan lacks.
  const r = await gh.uploadAsset(releaseId, name, request.body, expectedSize, type);
  if (r.status === 422) {
    const old = await gh.findAsset(releaseId, name);
    if (good(old, expectedSize)) return record(old, { already: true });
    if (!old) throw new GitHubError(422);
    await gh.deleteAsset(old.id);
    return json({ error: "retry" }, 409);
  }
  if (!r.ok) throw new GitHubError(r.status);
  const asset = await r.json();
  if (!good(asset, expectedSize)) {
    await gh.deleteAsset(asset.id);
    throw new GitHubError(r.status);
  }
  return record(asset);
}

async function complete({ registry, gh }, id) {
  const begun = await registry.beginComplete(id);
  if (begun.error) return problem(begun);
  if (begun.done) return json({ id, issue: begun.issue.number, url: begun.issue.url, already: true });
  let issue;
  try {
    const s = begun.submission;
    const made =
      (begun.retry ? await gh.findIssue(id) : null) ??
      (await gh.createIssue(issueTitle(id, s), issueBody(id, s, begun.files, begun.thumbnailUrl)));
    issue = { number: made.number, url: made.html_url };
  } catch (e) {
    await registry.failComplete(id);
    throw e;
  }
  await registry.finishComplete(id, issue);
  return json({ id, issue: issue.number, url: issue.url });
}

async function abort({ registry, gh }, id) {
  const begun = await registry.beginAbort(id);
  if (begun.error) return problem(begun);
  if (!begun.done) {
    if (begun.checkIssue) {
      const found = await gh.findIssue(id);
      if (found) {
        await registry.finishComplete(id, { number: found.number, url: found.html_url });
        return json({ error: "complete" }, 409);
      }
    }
    const releaseId = begun.releaseId ?? (await gh.findRelease(id))?.id;
    if (releaseId !== undefined) await gh.deleteRelease(releaseId);
    await registry.aborted(id);
  }
  return json({ id, state: "aborted" });
}

export async function handle(request, { env, registry, fetch, now = Date.now }) {
  const context = { env, registry, fetch, now, gh: github(env, fetch), limits: limitsFrom(env) };
  const pathname = new URL(request.url).pathname;
  if (pathname === "/v1/help") {
    if (request.method !== "POST") return json({ error: "not_found" }, 404);
    try {
      return await help(request, context);
    } catch (e) {
      if (e instanceof GitHubError) return json({ error: "github", status: e.status }, 502);
      console.error(e?.stack ?? String(e));
      return json({ error: "internal" }, 500);
    }
  }
  const logUpload = pathname.match(/^\/v1\/help\/([0-9a-f]{16})\/logs\/(\d{1,2})$/);
  if (logUpload) {
    if (request.method !== "PUT") return json({ error: "not_found" }, 404);
    try {
      return await putHelpLog(request, context, logUpload[1], Number(logUpload[2]));
    } catch (e) {
      if (e instanceof GitHubError) return json({ error: "github", status: e.status }, 502);
      console.error(e?.stack ?? String(e));
      return json({ error: "internal" }, 500);
    }
  }
  const match = pathname.match(/^\/v1\/submissions(?:\/([^/]+)(\/.*)?)?$/);
  if (!match) return json({ error: "not_found" }, 404);
  const [, id, rest = ""] = match;
  const method = request.method;
  try {
    if (id === undefined) {
      return method === "POST" ? await create(request, context) : json({ error: "not_found" }, 404);
    }
    if (!/^[0-9a-f]{16}$/.test(id)) return json({ error: "bad_id" }, 400);
    if (method === "DELETE" && rest === "") return await abort(context, id);
    if (method === "GET" && rest === "/parts") {
      const status = await context.registry.status(id);
      return status.error ? problem(status) : json(status);
    }
    if (method === "POST" && rest === "/complete") return await complete(context, id);
    const part = rest.match(/^\/files\/(\d{1,4})\/parts\/(\d{1,4})$/);
    if (method === "PUT" && part) return await putPart(request, context, id, Number(part[1]), Number(part[2]));
    return json({ error: "not_found" }, 404);
  } catch (e) {
    if (e instanceof GitHubError) return json({ error: "github", status: e.status }, 502);
    console.error(e?.stack ?? String(e));
    return json({ error: "internal" }, 500);
  }
}
