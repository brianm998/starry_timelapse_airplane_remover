// The review issue. Everything the submitter typed goes inside a code fence, where it can neither
// format, link nor mention anyone.
import { issueTitlePrefix, releaseTag } from "./github.js";

export function fenced(value) {
  const longest = (String(value).match(/`+/g) ?? []).reduce((n, run) => Math.max(n, run.length), 0);
  const fence = "`".repeat(Math.max(3, longest + 1));
  return `${fence}text\n${value}\n${fence}`;
}

export const oneLine = (v) => String(v ?? "none").replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, " ");

export function issueTitle(id, s) {
  return `${issueTitlePrefix(id)}(${s.sequence.kind}, ${s.frames.length} frames, ${s.precision})`;
}

export function issueBody(id, s, files, thumbnailUrl) {
  const q = s.sequence;
  const metadata = [
    ["id", id],
    ["kind", q.kind],
    ["precision", s.precision],
    ["sequence", q.name],
    ["scene_group", s.scene_group],
    ["frames submitted", s.frames.length],
    ["frames in sequence", q.frame_count],
    ["masks", s.masks.length],
    ["size", `${q.width}x${q.height}`],
    ["bit_depth", q.bit_depth],
    ["format", q.format],
    ["auto_mask", s.auto_mask ? "yes" : "no"],
    ["star_version", s.star_version],
    ["licence", s.licence],
    ["created", s.created],
    ["files", files.length],
    ["bytes", files.reduce((n, f) => n + f.size, 0)],
  ];
  return [
    `Draft release \`${releaseTag(id)}\`.`,
    "",
    thumbnailUrl ? `![overlay thumbnail](${thumbnailUrl})\n\n[thumbnail.jpg](${thumbnailUrl})` : "No thumbnail.",
    "",
    "## Metadata",
    "",
    fenced(metadata.map(([k, v]) => `${k}: ${oneLine(v)}`).join("\n")),
    "",
    "## Tags",
    "",
    fenced(s.tags?.length ? s.tags.map(oneLine).join("\n") : "none"),
    "",
    "## Notes",
    "",
    fenced(s.notes || "none"),
    "",
  ].join("\n");
}
