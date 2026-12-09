// Submission state and per-IP limits. Runs inside one Durable Object (see index.js); `storage` is the
// Durable Object storage API (get, put, delete, list).
//
// Keys: sub:<id> record, doc:<id> submission.json, part:<id>:<file>:<part>, ip:<hash> creation times, help:<hash> help request times.
// States: creating -> open <-> completing -> complete; creating/open -> aborted.
import { COMPLETING_STALE_MS, DAY_MS, HOUR_MS } from "./limits.js";
import { partCount, THUMBNAIL } from "./validate.js";

const INCOMPLETE = new Set(["creating", "open", "completing"]);
/** Records of finished submissions are kept this long. */
export const KEEP_FINISHED_MS = 30 * DAY_MS;

/** A help log upload that died leaves its file marked busy this long. */
const HELP_LOG_BUSY_MS = 10 * 60 * 1000;
/** Files still missing this long after the request are reported on the issue. */
export const HELP_LOG_WAIT_MS = HOUR_MS;

function sameToken(a, b) {
  if (typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

const err = (status, error, extra = {}) => ({ status, error, ...extra });

export class Registry {
  #queue = Promise.resolve();

  constructor(storage, limits, now = Date.now) {
    this.storage = storage;
    this.limits = limits;
    this.now = now;
  }

  /** One operation at a time: every check and the write that follows it are atomic. */
  #atomic(fn) {
    const run = this.#queue.then(fn);
    this.#queue = run.catch(() => {});
    return run;
  }

  #get(id) {
    return this.storage.get(`sub:${id}`);
  }

  #save(rec) {
    return this.storage.put(`sub:${rec.id}`, rec);
  }

  #expired(rec) {
    return this.now() - rec.created >= this.limits.ABANDON_AFTER_HOURS * HOUR_MS;
  }

  #completingNow(rec) {
    return rec.state === "completing" && this.now() - rec.completingAt < COMPLETING_STALE_MS;
  }

  /** `{ rec }`, or why it cannot be worked on. */
  async #live(id) {
    const rec = await this.#get(id);
    if (!rec || rec.failed) return err(404, "not_found");
    if (rec.state === "aborted") return err(410, "aborted");
    if (rec.state !== "complete" && this.#expired(rec) && !this.#completingNow(rec)) return err(410, "expired");
    return { rec };
  }

  async #deleteParts(id) {
    const keys = [...(await this.storage.list({ prefix: `part:${id}:` })).keys()];
    // The storage API takes at most 128 keys at a time.
    for (let i = 0; i < keys.length; i += 128) await this.storage.delete(keys.slice(i, i + 128));
  }

  async #finish(rec, state, extra = {}) {
    await this.#save({ ...rec, ...extra, state, finished: this.now() });
    await this.#deleteParts(rec.id);
    await this.storage.delete(`doc:${rec.id}`);
  }

  async #recent(ipHash) {
    const times = (await this.storage.get(`ip:${ipHash}`)) ?? [];
    return times.filter((t) => this.now() - t < DAY_MS);
  }

  /** Counts a help request against the IP's daily limit, atomically. */
  reserveHelp(ipHash, now = this.now()) {
    return this.#atomic(async () => {
      const times = ((await this.storage.get(`help:${ipHash}`)) ?? []).filter((t) => now - t < DAY_MS);
      if (times.length >= this.limits.HELP_PER_IP_PER_DAY) return err(429, "rate_limited");
      await this.storage.put(`help:${ipHash}`, [...times, now]);
      return {};
    });
  }

  /** The private log upload of a help request: `hl:<id>`. */
  createHelpLogs(rec) {
    return this.#atomic(async () => {
      await this.storage.put(`hl:${rec.id}`, { ...rec, created: this.now(), commented: false });
      return {};
    });
  }

  /** Called before a log is streamed. The token is checked first; a refused attempt uses nothing up. */
  beginHelpLog(id, index, token, length) {
    return this.#atomic(async () => {
      const rec = await this.storage.get(`hl:${id}`);
      if (!rec) return err(404, "not_found");
      if (!sameToken(rec.token, token)) return err(403, "bad_token");
      const log = rec.logs[index];
      if (!log) return err(404, "no_such_log");
      const busy = log.busyAt !== undefined && this.now() - log.busyAt < HELP_LOG_BUSY_MS;
      if (log.done || busy) return err(409, "already_uploaded");
      if (length > log.size) return err(413, "log_too_large", { expected: log.size });
      if (length !== log.size) return err(400, "wrong_length", { expected: log.size });
      log.busyAt = this.now();
      await this.storage.put(`hl:${id}`, rec);
      return { release: rec.release, name: log.name, size: log.size };
    });
  }

  /** The upload ended. `ok` false frees the file for another try. `last` is set when the issue needs its comment. */
  endHelpLog(id, index, ok) {
    return this.#atomic(async () => {
      const rec = await this.storage.get(`hl:${id}`);
      if (!rec) return {};
      const log = rec.logs[index];
      delete log.busyAt;
      if (ok) log.done = true;
      await this.storage.put(`hl:${id}`, rec);
      return { last: ok && !rec.commented && rec.logs.every((l) => l.done), rec };
    });
  }

  helpCommented(id) {
    return this.#atomic(async () => {
      const rec = await this.storage.get(`hl:${id}`);
      if (rec) await this.storage.put(`hl:${id}`, { ...rec, commented: true });
      return {};
    });
  }

  /** `stale`: uncommented after the wait (or complete); `expired`: past retention, release to delete. */
  dueHelpLogs() {
    return this.#atomic(async () => {
      const stale = [];
      const expired = [];
      for (const rec of (await this.storage.list({ prefix: "hl:" })).values()) {
        const age = this.now() - rec.created;
        if (age >= this.limits.HELP_LOG_RETENTION_DAYS * DAY_MS) expired.push(rec);
        else if (!rec.commented && age >= HELP_LOG_WAIT_MS) stale.push(rec);
      }
      return { stale, expired };
    });
  }

  forgetHelpLogs(id) {
    return this.#atomic(async () => {
      await this.storage.delete(`hl:${id}`);
      return {};
    });
  }

  /** Takes the id and the IP's slot, if the limits allow. */
  reserve({ id, ipHash, files, submission }) {
    return this.#atomic(async () => {
      const recent = await this.#recent(ipHash);
      if (recent.length >= this.limits.SUBMISSIONS_PER_IP_PER_DAY) return err(429, "daily_limit");
      let open = 0;
      for (const r of (await this.storage.list({ prefix: "sub:" })).values()) {
        if (r.ipHash === ipHash && INCOMPLETE.has(r.state) && !r.failed && !this.#expired(r)) open++;
      }
      if (open >= this.limits.OPEN_PER_IP) return err(429, "concurrent_limit");
      if (await this.#get(id)) return err(409, "id_taken");
      const created = this.now();
      await this.storage.put(`ip:${ipHash}`, [...recent, created]);
      await this.storage.put(`doc:${id}`, submission);
      await this.#save({ id, ipHash, state: "creating", created, partSize: this.limits.MAX_PART_BYTES, files });
      return {};
    });
  }

  setRelease(id, releaseId) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (rec) await this.#save({ ...rec, releaseId });
      return {};
    });
  }

  opened(id) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (rec?.state !== "creating") return err(409, "not_open");
      await this.#save({ ...rec, state: "open" });
      return {};
    });
  }

  /**
   * Creation failed: the attempt does not count against the IP. With `releaseGone` false the record
   * is kept (marked failed) so that the cron can delete what is left on GitHub.
   */
  createFailed(id, releaseGone) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (!rec) return {};
      const times = await this.#recent(rec.ipHash);
      const i = times.indexOf(rec.created);
      if (i >= 0) times.splice(i, 1);
      await this.storage.put(`ip:${rec.ipHash}`, times);
      if (releaseGone) await this.storage.delete([`sub:${id}`, `doc:${id}`]);
      else await this.#save({ ...rec, failed: true });
      return {};
    });
  }

  status(id) {
    return this.#atomic(async () => {
      const { rec, ...problem } = await this.#live(id);
      if (!rec) return problem;
      const parts = await this.storage.list({ prefix: `part:${id}:` });
      const files = rec.files.map((f, index) => {
        const total = partCount(f.size, rec.partSize);
        const received = [];
        for (let n = 0; n < total; n++) {
          if (rec.state === "complete" || parts.get(`part:${id}:${index}:${n}`)?.done) received.push(n);
        }
        return { index, path: f.path, size: f.size, parts: total, received };
      });
      return { id, state: rec.state, part_size: rec.partSize, files };
    });
  }

  /** Called before a part is streamed. Returns only what the Worker needs, to spare its CPU time. */
  beginPart(id, file, part, length) {
    return this.#atomic(async () => {
      const { rec, ...problem } = await this.#live(id);
      if (!rec) return problem;
      if (rec.state !== "open" || rec.aborting) return err(409, "not_open");
      const f = rec.files[file];
      if (!f || part >= partCount(f.size, rec.partSize)) return err(404, "no_such_part");
      const expectedSize = Math.min(rec.partSize, f.size - part * rec.partSize);
      if (length > expectedSize) return err(413, "part_too_large", { expected: expectedSize });
      if (length !== expectedSize) return err(400, "wrong_length", { expected: expectedSize });
      const key = `part:${id}:${file}:${part}`;
      const previous = (await this.storage.get(key)) ?? null;
      if (!previous) await this.storage.put(key, { done: false });
      return { releaseId: rec.releaseId, expectedSize, previous, thumbnail: f.path === THUMBNAIL };
    });
  }

  recordPart(id, file, part, asset) {
    return this.#atomic(async () => {
      const { rec, ...problem } = await this.#live(id);
      if (!rec) return problem;
      if (rec.state !== "open" || rec.aborting) return err(409, "not_open");
      await this.storage.put(`part:${id}:${file}:${part}`, { done: true, ...asset });
      return {};
    });
  }

  beginComplete(id) {
    return this.#atomic(async () => {
      const { rec, ...problem } = await this.#live(id);
      if (!rec) return problem;
      if (rec.state === "complete") return { done: true, issue: rec.issue };
      if (this.#completingNow(rec)) return err(409, "completing");
      if (rec.state === "creating" || rec.aborting) return err(409, "not_open");
      const parts = await this.storage.list({ prefix: `part:${id}:` });
      const missing = [];
      let thumbnailUrl = null;
      rec.files.forEach((f, file) => {
        for (let part = 0; part < partCount(f.size, rec.partSize); part++) {
          const p = parts.get(`part:${id}:${file}:${part}`);
          if (!p?.done) missing.push({ file, path: f.path, part });
          else if (f.path === THUMBNAIL) thumbnailUrl = p.url;
        }
      });
      if (missing.length) return err(409, "incomplete", { missing });
      // An earlier attempt may have opened the issue and died before saying so.
      const retry = Boolean(rec.issueAttempted);
      await this.#save({ ...rec, state: "completing", completingAt: this.now(), issueAttempted: true });
      const files = rec.files.map(({ path, size }) => ({ path, size }));
      return { retry, thumbnailUrl, files, submission: await this.storage.get(`doc:${id}`) };
    });
  }

  finishComplete(id, issue) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (!rec) return err(404, "not_found");
      await this.#finish(rec, "complete", { issue });
      return {};
    });
  }

  failComplete(id) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (rec?.state === "completing") await this.#save({ ...rec, state: "open" });
      return {};
    });
  }

  beginAbort(id) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (!rec || rec.failed) return err(404, "not_found");
      if (rec.state === "aborted") return { done: true };
      if (rec.state === "complete") return err(409, "complete");
      if (this.#completingNow(rec)) return err(409, "completing");
      // From here on parts and complete are refused; the cron finishes the job if the caller cannot.
      await this.#save({ ...rec, state: rec.state === "completing" ? "open" : rec.state, aborting: true });
      // A complete that failed or died may have opened the issue: that release must not be deleted.
      return { releaseId: rec.releaseId, checkIssue: Boolean(rec.issueAttempted) };
    });
  }

  aborted(id) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (rec) await this.#finish(rec, "aborted");
      return {};
    });
  }

  /**
   * Incomplete submissions the cron must look at, least recently tried first: abandoned ones, failed
   * or half-aborted ones, and dead `complete` calls.
   */
  due(max) {
    return this.#atomic(async () => {
      const out = [];
      for (const r of (await this.storage.list({ prefix: "sub:" })).values()) {
        if (!INCOMPLETE.has(r.state) || this.#completingNow(r)) continue;
        const remove = this.#expired(r) || Boolean(r.failed) || Boolean(r.aborting);
        if (!remove && r.state !== "completing") continue;
        out.push({
          id: r.id,
          releaseId: r.releaseId,
          remove,
          checkIssue: Boolean(r.issueAttempted),
          order: r.triedAt ?? r.created,
        });
      }
      return out.sort((a, b) => a.order - b.order).slice(0, max);
    });
  }

  /** Marks a cron attempt, so that records that keep failing cannot starve the others. */
  tried(id) {
    return this.#atomic(async () => {
      const rec = await this.#get(id);
      if (rec) await this.#save({ ...rec, triedAt: this.now() });
      return {};
    });
  }

  /** The release is gone: forget the submission. The IP's daily count is kept apart and stays. */
  forget(id) {
    return this.#atomic(async () => {
      await this.#deleteParts(id);
      await this.storage.delete([`sub:${id}`, `doc:${id}`]);
      return {};
    });
  }

  /** Drops old records of finished submissions and old IP counts. Touches nothing on GitHub. */
  purge() {
    return this.#atomic(async () => {
      for (const [key, r] of await this.storage.list({ prefix: "sub:" })) {
        if (!INCOMPLETE.has(r.state) && this.now() - r.finished >= KEEP_FINISHED_MS) await this.storage.delete(key);
      }
      for (const prefix of ["ip:", "help:"]) {
        for (const [key, times] of await this.storage.list({ prefix })) {
          if (times.every((t) => this.now() - t >= DAY_MS)) await this.storage.delete(key);
        }
      }
      return {};
    });
  }
}
