// POST /v1/help: validation and the issue text. Everything the user typed goes inside a code fence.
import { fenced, oneLine } from "./issue.js";

const CLIENTS = ["gui", "desktop", "cli"];
const MAX_ENTRIES = 64;
const MAX_VALUE = 500;
const KEY = /^[a-z0-9_.]{1,48}$/;

const LOG_NAME = /^[A-Za-z0-9._-]{1,80}\.txt\.gz$/;

const bad = (message, status = 400, error = "invalid") => ({ status, error, message });

/** `{ help }` with the cleaned request, or `{ status, error, message }`. */
export function validateHelp(body, limits) {
  if (body === null || typeof body !== "object" || Array.isArray(body)) return bad("body must be an object");
  if (body.protocol !== 1) return bad("protocol must be 1", 400, "unknown_schema");
  const { summary, description, system, client } = body;
  if (typeof summary !== "string") return bad("summary must be a string");
  const title = summary.trim();
  const max = limits.MAX_HELP_SUMMARY_CHARS;
  if (title.length < 1 || title.length > max) return bad(`summary must be 1-${max} characters`);
  const maxText = limits.MAX_HELP_DESCRIPTION_CHARS;
  if (typeof description !== "string" || description.length > maxText) {
    return bad(`description must be a string of at most ${maxText} characters`);
  }
  if (!CLIENTS.includes(client)) return bad(`client must be one of ${CLIENTS.join(", ")}`);
  let entries = [];
  if (system !== null && system !== undefined) {
    if (typeof system !== "object" || Array.isArray(system)) return bad("system must be an object or null");
    entries = Object.entries(system);
    if (entries.length > MAX_ENTRIES) return bad(`system holds at most ${MAX_ENTRIES} entries`);
    for (const [k, v] of entries) {
      if (!KEY.test(k)) return bad(`system key ${JSON.stringify(k).slice(0, 60)} must match ${KEY}`);
      if (typeof v !== "string" || v.length > MAX_VALUE) return bad(`system value of ${k} must be a string of at most ${MAX_VALUE} characters`);
    }
  }
  let logs = [];
  if (body.logs !== undefined && body.logs !== null) {
    const more = validateLogs(body.logs, limits);
    if (more.error) return more;
    logs = more.logs;
  }
  return { help: { summary: title, description, system: entries, client, logs } };
}

/** `{ logs }` as `[{ name, size }]`, or the problem. Nothing is uploaded or created for a refused list. */
function validateLogs(logs, limits) {
  if (!Array.isArray(logs)) return bad("logs must be an array");
  if (logs.length > limits.MAX_HELP_LOGS) return bad(`at most ${limits.MAX_HELP_LOGS} logs`);
  const out = [];
  let total = 0;
  for (const l of logs) {
    if (l === null || typeof l !== "object" || Array.isArray(l)) return bad("each log must be an object");
    if (typeof l.name !== "string" || !LOG_NAME.test(l.name)) return bad(`log name must match ${LOG_NAME}`);
    if (out.some((o) => o.name === l.name)) return bad("log names must be distinct");
    if (!Number.isSafeInteger(l.size) || l.size < 1) return bad("log size must be a positive integer");
    if (l.size > limits.MAX_HELP_LOG_BYTES) {
      return bad(`a log is at most ${limits.MAX_HELP_LOG_BYTES} bytes`, 413, "log_too_large");
    }
    total += l.size;
    out.push({ name: l.name, size: l.size });
  }
  if (total > limits.MAX_HELP_LOG_TOTAL_BYTES) {
    return bad(`logs total at most ${limits.MAX_HELP_LOG_TOTAL_BYTES} bytes`, 413, "log_too_large");
  }
  return { logs: out };
}

/** The comment on the public issue. Names the files and the private release; never any log content. */
export function helpLogComment({ logs, releaseUrl }) {
  const missing = logs.filter((l) => !l.done);
  const got = logs.length - missing.length;
  const lines = [];
  if (got > 0) lines.push(`${got} log file(s) attached privately for the maintainers: ${releaseUrl}`);
  if (missing.length > 0) {
    lines.push(`${missing.length} log file(s) never arrived: ${missing.map((l) => l.name).join(", ")}`);
  }
  return lines.join("\n\n");
}

export const helpIssueTitle = ({ summary }) => `Help: ${oneLine(summary)}`;

export function helpIssueBody({ description, system, client }) {
  const lines = [["client", client], ...system].map(([k, v]) => `${k}: ${oneLine(v)}`);
  return [
    "## Description",
    "",
    fenced(description || "none"),
    "",
    "## System",
    "",
    fenced(lines.join("\n")),
    "",
    "Sent from star's in-app help (relay)",
    "",
  ].join("\n");
}
