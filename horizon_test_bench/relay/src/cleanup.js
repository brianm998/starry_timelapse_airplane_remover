// The cron: deletes submissions not completed in time, and settles `complete` calls that died.
import { github } from "./github.js";
import { commentOnHelp } from "./router.js";

export const MAX_RECORDS_PER_RUN = 15;
/**
 * The free plan allows 50 subrequests per invocation. One record takes at most 21 GitHub calls (two
 * ten-page walks and a delete), so none is started after this many.
 */
export const CALL_BUDGET = 25;

export async function cleanup({ env, registry, fetch }) {
  const gh = github(env, fetch);
  const result = { deleted: [], completed: [], failed: [] };
  for (const r of await registry.due(MAX_RECORDS_PER_RUN)) {
    if (gh.calls >= CALL_BUDGET) break;
    try {
      await registry.tried(r.id);
      const issue = r.checkIssue ? await gh.findIssue(r.id) : null;
      if (issue) {
        await registry.finishComplete(r.id, { number: issue.number, url: issue.html_url });
        result.completed.push(r.id);
      } else if (r.remove) {
        const releaseId = r.releaseId ?? (await gh.findRelease(r.id))?.id;
        if (releaseId !== undefined) await gh.deleteRelease(releaseId);
        await registry.forget(r.id);
        result.deleted.push(r.id);
      }
      // Otherwise a `complete` died before opening the issue; the client may call it again.
    } catch (e) {
      // The record stays, so a later run tries again.
      result.failed.push(r.id);
      console.error(`cleanup of ${r.id} failed: ${e?.message ?? e}`);
    }
  }
  await cleanupHelpLogs({ env, registry, fetch }, gh);
  await registry.purge();
  return result;
}

/**
 * Help-request logs: comment on issues whose files did not all arrive within the hour, and delete the
 * `help-<n>` releases (and records) past retention. Only releases the registry made are touched, so an
 * `incoming-` release is never reached. Shares the call budget.
 */
async function cleanupHelpLogs({ env, registry, fetch }, gh) {
  const { stale, expired } = await registry.dueHelpLogs();
  for (const rec of stale) {
    if (gh.calls >= CALL_BUDGET) return;
    try {
      await commentOnHelp(env, fetch, registry, rec);
      gh.calls++;
    } catch (e) {
      console.error(`help comment of ${rec.id} failed: ${e?.message ?? e}`);
    }
  }
  for (const rec of expired) {
    if (gh.calls >= CALL_BUDGET) return;
    try {
      await gh.deleteRelease(rec.release);
      await registry.forgetHelpLogs(rec.id);
    } catch (e) {
      console.error(`help release of ${rec.id} failed: ${e?.message ?? e}`);
    }
  }
}
