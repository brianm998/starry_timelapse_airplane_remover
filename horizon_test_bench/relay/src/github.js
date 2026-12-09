// The few GitHub REST calls the relay makes. Every failure is a GitHubError carrying GitHub's status
// (0 when no answer came), so a bad token or a rate limit is reported, never mistaken for "absent".
export const LABEL = "horizon-submission";
export const HELP_LABEL = "user-help";
const MAX_PAGES = 10;

export class GitHubError extends Error {
  constructor(status) {
    super(`GitHub answered ${status}`);
    this.status = status;
  }
}

export const releaseTag = (id) => `incoming-${id}`;
/** Help-request log releases. Not `incoming-`: the horizon drain and the cron treat that prefix as submissions. */
export const helpReleaseTag = (number) => `help-${number}`;
export const issueTitlePrefix = (id) => `Horizon submission ${id} `;

export function github(env, fetchImpl) {
  const api = { calls: 0 };

  async function send(path, init = {}, host = "api.github.com") {
    api.calls++;
    try {
      return await fetchImpl(`https://${host}/repos/${env.GITHUB_OWNER}/${env.REPO}${path}`, {
        ...init,
        headers: {
          authorization: `Bearer ${env.GITHUB_TOKEN}`,
          accept: "application/vnd.github+json",
          "user-agent": "upload-relay",
          ...(init.headers || {}),
        },
      });
    } catch {
      throw new GitHubError(0);
    }
  }

  async function json(path, init) {
    const r = await send(path, init);
    if (!r.ok) throw new GitHubError(r.status);
    return r.json();
  }

  /** The first item of a paged list that matches, else null. */
  async function find(path, match) {
    const join = path.includes("?") ? "&" : "?";
    for (let page = 1; page <= MAX_PAGES; page++) {
      const list = await json(`${path}${join}per_page=100&page=${page}`);
      const hit = list.find(match);
      if (hit) return hit;
      if (list.length < 100) break;
    }
    return null;
  }

  async function remove(path) {
    const r = await send(path, { method: "DELETE" });
    if (!r.ok && r.status !== 404) throw new GitHubError(r.status);
  }

  return Object.assign(api, {
    createRelease: (id) =>
      json("/releases", {
        method: "POST",
        body: JSON.stringify({ tag_name: releaseTag(id), name: releaseTag(id), draft: true }),
      }),
    createHelpRelease: (number) =>
      json("/releases", {
        method: "POST",
        body: JSON.stringify({ tag_name: helpReleaseTag(number), name: helpReleaseTag(number), draft: true }),
      }),
    commentIssue: (number, body) =>
      json(`/issues/${number}/comments`, { method: "POST", body: JSON.stringify({ body }) }),
    // Draft releases are not reachable by tag; walk the list.
    findRelease: (id) => find("/releases", (r) => r.tag_name === releaseTag(id)),
    deleteRelease: (releaseId) => remove(`/releases/${releaseId}`),
    /** Returns the raw Response: the caller treats 422 (name taken) differently. */
    uploadAsset: (releaseId, name, body, length, type) =>
      send(
        `/releases/${releaseId}/assets?name=${encodeURIComponent(name)}`,
        { method: "POST", body, headers: { "content-type": type, "content-length": String(length) } },
        "uploads.github.com",
      ),
    findAsset: (releaseId, name) => find(`/releases/${releaseId}/assets`, (a) => a.name === name),
    deleteAsset: (assetId) => remove(`/releases/assets/${assetId}`),
    findIssue: (id) =>
      find(`/issues?state=all&labels=${LABEL}`, (i) => !i.pull_request && i.title.startsWith(issueTitlePrefix(id))),
    createIssue: (title, body, labels = [LABEL]) =>
      json("/issues", { method: "POST", body: JSON.stringify({ title, body, labels }) }),
  });
}
