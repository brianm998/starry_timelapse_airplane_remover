// In-memory stand-ins for Durable Object storage and for GitHub, and a relay wired to both.
import { createHash } from "node:crypto";
import { cleanup } from "../src/cleanup.js";
import { limitsFrom } from "../src/limits.js";
import { Registry } from "../src/registry.js";
import { handle } from "../src/router.js";

export class FakeStorage {
  data = new Map();
  async get(key) {
    return structuredClone(this.data.get(key));
  }
  async put(key, value) {
    this.data.set(key, structuredClone(value));
  }
  async delete(keys) {
    if (Array.isArray(keys) && keys.length > 128) throw new Error("more than 128 keys");
    for (const k of [keys].flat()) this.data.delete(k);
  }
  async list({ prefix }) {
    return new Map(
      [...this.data].filter(([k]) => k.startsWith(prefix)).sort().map(([k, v]) => [k, structuredClone(v)]),
    );
  }
}

const reply = (body, status = 200) => new Response(status === 204 ? null : JSON.stringify(body), { status });

export class FakeGitHub {
  releases = [];
  issues = [];
  helpIssues = [];
  /** Comments on help issues: `{ issue, body }`. */
  comments = [];
  /** Set by makeRelay: a `{ time }` giving the release `created_at`. */
  clock = null;
  calls = [];
  nextId = 1;
  /** Each rule `(method, url) => Response | "throw" | undefined` is used once, when it answers. */
  rules = [];

  failOnce(method, pattern, answer = 500) {
    this.rules.push((m, u) => {
      if (m !== method || !pattern.test(u)) return undefined;
      return answer === "throw" ? "throw" : reply({}, answer);
    });
  }

  asset(releaseId, name) {
    return this.releases.find((r) => r.id === releaseId)?.assets.find((a) => a.name === name);
  }

  fetch = async (input, init = {}) => {
    const url = new URL(input);
    const method = init.method ?? "GET";
    this.calls.push(`${method} ${url.pathname}${url.search}`);
    for (let i = 0; i < this.rules.length; i++) {
      const answer = this.rules[i](method, url.href);
      if (answer === undefined) continue;
      this.rules.splice(i, 1);
      if (answer === "throw") throw new TypeError("network");
      return answer;
    }
    if (init.headers.authorization !== "Bearer test-token") return reply({}, 401);
    let c;
    if ((c = url.pathname.match(/^\/repos\/owner\/help\/issues\/(\d+)\/comments$/)) && method === "POST") {
      const comment = { issue: Number(c[1]), body: JSON.parse(init.body).body };
      this.comments.push(comment);
      return reply(comment, 201);
    }
    if (url.pathname.startsWith("/repos/owner/help/issues") && method === "POST") {
      const number = this.nextId++;
      const issue = { number, ...JSON.parse(init.body), html_url: `https://github.com/owner/help/issues/${number}` };
      this.helpIssues.push(issue);
      return reply(issue, 201);
    }
    const path = url.pathname.replace("/repos/owner/data", "");
    const page = (list) => {
      const n = Number(url.searchParams.get("page") ?? 1);
      return reply(list.slice((n - 1) * 100, n * 100).map(({ bytes, ...rest }) => rest));
    };
    let m;
    if (path === "/releases" && method === "POST") {
      const body = JSON.parse(init.body);
      const id = this.nextId++;
      const release = {
        id,
        ...body,
        assets: [],
        html_url: `https://github.com/owner/data/releases/tag/untagged-${id}`,
        created_at: new Date(this.clock?.time ?? Date.now()).toISOString(),
      };
      this.releases.push(release);
      return reply(release, 201);
    }
    if (path === "/releases") return page(this.releases);
    if ((m = path.match(/^\/releases\/assets\/(\d+)$/)) && method === "DELETE") {
      for (const r of this.releases) r.assets = r.assets.filter((a) => a.id !== Number(m[1]));
      return reply(null, 204);
    }
    if ((m = path.match(/^\/releases\/(\d+)\/assets$/))) {
      const release = this.releases.find((r) => r.id === Number(m[1]));
      if (!release) return reply({}, 404);
      if (method === "GET") return page(release.assets);
      if (url.hostname !== "uploads.github.com") return reply({}, 404);
      const name = url.searchParams.get("name");
      const bytes = Buffer.from(await new Response(init.body).arrayBuffer());
      if (release.assets.some((a) => a.name === name)) return reply({}, 422);
      const asset = {
        id: this.nextId++,
        name,
        size: bytes.length,
        state: "uploaded",
        content_type: init.headers["content-type"],
        browser_download_url: `https://github.com/owner/data/releases/download/untagged-${release.id}/${name}`,
        bytes,
      };
      release.assets.push(asset);
      const { bytes: _, ...seen } = asset;
      return reply(seen, 201);
    }
    if ((m = path.match(/^\/releases\/(\d+)$/)) && method === "DELETE") {
      const before = this.releases.length;
      this.releases = this.releases.filter((r) => r.id !== Number(m[1]));
      return reply(null, before === this.releases.length ? 404 : 204);
    }
    if (path === "/issues" && method === "POST") {
      const number = this.nextId++;
      const issue = { number, ...JSON.parse(init.body), html_url: `https://github.com/owner/data/issues/${number}` };
      this.issues.push(issue);
      return reply(issue, 201);
    }
    if (path === "/issues") return page(this.issues);
    return reply({ unexpected: path }, 404);
  };
}

export function makeRelay(vars = {}) {
  const env = { GITHUB_OWNER: "owner", REPO: "data", HELP_REPO: "help", GITHUB_TOKEN: "test-token", ...vars };
  const clock = { time: Date.parse("2026-11-28T00:00:00Z") };
  const now = () => clock.time;
  const storage = new FakeStorage();
  const registry = new Registry(storage, limitsFrom(env), now);
  const gh = new FakeGitHub();
  gh.clock = clock;
  const deps = { env, registry, fetch: gh.fetch, now };

  async function call(method, path, { body, headers = {}, ip = "203.0.113.7" } = {}) {
    const init = { method, headers: { "cf-connecting-ip": ip, ...headers } };
    if (body !== undefined) {
      init.body = typeof body === "string" || body instanceof Uint8Array ? body : JSON.stringify(body);
      init.headers["content-length"] ??= String(Buffer.byteLength(init.body));
    }
    const r = await handle(new Request(`https://relay.test${path}`, init), deps);
    return { status: r.status, body: await r.json() };
  }

  return {
    env, clock, storage, registry, gh, call,
    cron: () => cleanup(deps),
    create: (sample, options) => call("POST", "/v1/submissions", { body: sample.body, ...options }),
    put: (id, file, part, bytes, options) =>
      call("PUT", `/v1/submissions/${id}/files/${file}/parts/${part}`, { body: bytes, ...options }),
    async uploadAll(id, sample, partSize = limitsFrom(env).MAX_PART_BYTES) {
      for (let file = 0; file < sample.contents.length; file++) {
        const bytes = sample.contents[file];
        for (let part = 0; part * partSize < bytes.length; part++) {
          const r = await this.put(id, file, part, bytes.subarray(part * partSize, (part + 1) * partSize));
          if (r.status !== 200) throw new Error(`part ${file}/${part}: ${r.status} ${JSON.stringify(r.body)}`);
        }
      }
    },
  };
}

export const sha = (bytes) => createHash("sha256").update(bytes).digest("hex");

/** A small valid submission: the create body and the bytes of each file, in the order of `files`. */
export function makeSample({ kind = "stationary", frames = 2, frameBytes = 25, notes = "", tags = [] } = {}) {
  const contents = [];
  const files = [];
  const add = (path, size) => {
    const bytes = new Uint8Array(size).map((_, i) => (i * 7 + files.length) % 251);
    contents.push(bytes);
    files.push({ path, size, sha256: sha(bytes) });
    return { file: path, sha256: files.at(-1).sha256 };
  };
  const frameList = Array.from({ length: frames }, (_, i) => {
    const name = `image_${i + 1}.tiff`;
    const role = kind === "moving" || i === 0 ? "masked" : "extra";
    return { name, index: i, role, ...add(`frames/${name}`, frameBytes) };
  });
  const masks =
    kind === "stationary"
      ? [{ ...add("masks/sky.tiff", 12), applies_to: "all", painted_on: frameList[0].name }]
      : frameList.map((f) => ({ ...add(`masks/${f.name}`, 12), applies_to: f.name }));
  add("thumbnail.jpg", 8);
  const submission = {
    schema: 1,
    licence: "CC0",
    star_version: "0.11.4",
    sequence: { name: "night", kind, frame_count: 300, width: 6000, height: 4000, bit_depth: 8, format: "tiff" },
    scene_group: "night",
    precision: "exact",
    frames: frameList,
    masks,
    auto_mask: null,
    tags,
    notes,
  };
  return { body: { protocol: 1, submission, files }, contents };
}
