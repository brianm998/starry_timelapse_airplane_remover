// Every limit of protocol v1. Each can be overridden by a Worker var of the same name.
export const DEFAULT_LIMITS = Object.freeze({
  MAX_PART_BYTES: 90 * 1024 * 1024, // the free plan caps a request body at 100 MB
  MAX_FILE_BYTES: 2e9, // a release asset must stay under 2 GiB
  MAX_SUBMISSION_BYTES: 20e9,
  SUBMISSIONS_PER_IP_PER_DAY: 3,
  OPEN_PER_IP: 1,
  ABANDON_AFTER_HOURS: 24,
  MAX_BODY_BYTES: 512 * 1024, // the create request
  MAX_THUMBNAIL_BYTES: 1e6,
  HELP_PER_IP_PER_DAY: 5,
  MAX_HELP_BODY_BYTES: 64 * 1024,
  MAX_HELP_SUMMARY_CHARS: 120,
  MAX_HELP_DESCRIPTION_CHARS: 20000,
  MAX_HELP_LOGS: 4,
  MAX_HELP_LOG_BYTES: 8 * 1024 * 1024,
  MAX_HELP_LOG_TOTAL_BYTES: 16 * 1024 * 1024,
  HELP_LOG_RETENTION_DAYS: 90,
  MAX_PARTS: 998, // 1000 assets per release, less submission.json and files.json
});

export const HOUR_MS = 3600 * 1000;
export const DAY_MS = 24 * HOUR_MS;
/** A `complete` that has not finished after this long is taken to be dead and may be retried. */
export const COMPLETING_STALE_MS = 5 * 60 * 1000;

export function limitsFrom(env = {}) {
  const out = {};
  for (const [name, value] of Object.entries(DEFAULT_LIMITS)) {
    const n = Number(env[name]);
    out[name] = Number.isInteger(n) && n > 0 ? n : value;
  }
  return out;
}
