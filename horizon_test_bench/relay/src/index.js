// Spike relay: chunked upload -> assets of a draft GitHub release. Bodies are streamed, never buffered.
const MAX_PART = 90 * 1024 * 1024;
const json = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json" } });

function gh(env, path, init = {}, host = "api.github.com") {
  return fetch(`https://${host}/repos/${env.GITHUB_OWNER}/${env.REPO}${path}`, {
    ...init,
    headers: {
      authorization: `Bearer ${env.GITHUB_TOKEN}`,
      accept: "application/vnd.github+json",
      "user-agent": "upload-relay",
      ...(init.headers || {}),
    },
  });
}

// Returns { rel } when found, { rel: null } when really absent, { status } when GitHub failed
// (401 token, 403/429 rate limit, 5xx), so a limit error is reported, not hidden as a 404.
async function findRelease(env, id) {
  // Draft releases are not reachable by tag; walk the list.
  for (let page = 1; page <= 10; page++) {
    const r = await gh(env, `/releases?per_page=100&page=${page}`);
    if (!r.ok) return { status: r.status };
    const list = await r.json();
    const hit = list.find((x) => x.tag_name === `incoming-${id}`);
    if (hit) return { rel: hit };
    if (list.length < 100) return { rel: null };
  }
  return { rel: null };
}

const missing = (f) =>
  f.status ? json({ error: "github", status: f.status }, 502) : json({ error: "no such submission" }, 404);

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const parts = url.pathname.split("/").filter(Boolean); // v1 submissions [id [parts n | complete]]
    if (parts[0] !== "v1" || parts[1] !== "submissions") return json({ error: "not found" }, 404);

    if (request.method === "POST" && parts.length === 2) {
      const id = crypto.randomUUID().replace(/-/g, "").slice(0, 16);
      const r = await gh(env, "/releases", {
        method: "POST",
        body: JSON.stringify({ tag_name: `incoming-${id}`, name: `incoming-${id}`, draft: true }),
      });
      if (!r.ok) return json({ error: "github", status: r.status }, 502);
      return json({ id });
    }

    const id = parts[2];
    if (!/^[0-9a-f]{16}$/.test(id || "")) return json({ error: "bad id" }, 400);

    if (request.method === "PUT" && parts[3] === "parts" && /^\d+$/.test(parts[4] || "")) {
      const len = Number(request.headers.get("content-length"));
      if (!len || len > MAX_PART) return json({ error: "content-length missing or over 90 MB" }, 413);
      const name = (url.searchParams.get("name") || "data").replace(/[^A-Za-z0-9._-]/g, "_");
      const f = await findRelease(env, id);
      if (!f.rel) return missing(f);
      const rel = f.rel;
      const up = await gh(
        env,
        `/releases/${rel.id}/assets?name=${encodeURIComponent(`${name}.part${parts[4]}`)}`,
        {
          method: "POST",
          body: request.body, // stream through
          headers: { "content-type": "application/octet-stream", "content-length": String(len) },
        },
        "uploads.github.com",
      );
      return json({ status: up.status }, up.ok ? 200 : 502);
    }

    if (request.method === "POST" && parts[3] === "complete") {
      const f = await findRelease(env, id);
      if (!f.rel) return missing(f);
      const rel = f.rel;
      return json({ assets: rel.assets.map((a) => ({ id: a.id, name: a.name, size: a.size })) });
    }
    return json({ error: "not found" }, 404);
  },
};
