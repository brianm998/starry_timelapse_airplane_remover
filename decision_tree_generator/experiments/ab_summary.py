"""Score every window under <ab-root> for both arms and print one markdown table.

    python3 ab_summary.py <ab-root> [window …]
"""
import json, os, re, sys
from ab_score import score

root = sys.argv[1]
windows = sys.argv[2:] or sorted(d for d in os.listdir(root) if os.path.exists(f"{root}/{d}/window.json") and os.path.isdir(f"{root}/{d}/runs"))


def timing(log):
    if not os.path.exists(log):
        return None, None, None
    text = open(log, errors="replace").read()
    m = re.search(r"([\d.]+) real\s+([\d.]+) user", text)
    rss = re.search(r"(\d+)\s+maximum resident set size", text)
    return (float(m.group(1)) if m else None, float(m.group(2)) if m else None, int(rss.group(1)) / 2**30 if rss else None)


print("| window | frames | labelled removes | arm | objects found | recall | removed blobs | right | wrong | unlabelled | precision | trashed | kept | wall s | cpu s | peak GB |")
print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
total = {}
for wname in windows:
    meta = json.load(open(f"{root}/{wname}/window.json"))
    for arm in ("legacy", "new"):
        temp = f"{root}/{wname}/runs/star_temp_{wname}_{arm}"
        if not os.path.isdir(f"{temp}/outliers"):
            continue
        t, frames = score(f"{root}/{wname}", temp)
        json.dump(dict(total=t, frames=frames), open(f"{root}/{wname}/runs/score_{arm}.json", "w"), indent=1)
        wall, cpu, rss = timing(f"{root}/{wname}/runs/{wname}_{arm}.log")
        judged = t["removed_right"] + t["removed_wrong"]
        print(f"| {wname} ({meta['first_copied'] + 5}–{meta['first_copied'] + meta['count_copied'] - 6}) | {t['frames']} | {t['label_remove']} | {arm} | {t['hit']} | "
              f"{t['hit'] / max(1, t['label_remove']):.2f} | {t['run_removed']} | {t['removed_right']} | {t['removed_wrong']} | {t['removed_unknown']} | "
              f"{t['removed_right'] / max(1, judged):.3f} | {t['run_trash']} | {t['run_blobs'] - t['run_removed']} | "
              f"{wall or 0:.0f} | {cpu or 0:.0f} | {rss or 0:.1f} |")
        acc = total.setdefault(arm, {})
        for k, v in t.items():
            acc[k] = acc.get(k, 0) + v
        acc["wall"] = acc.get("wall", 0) + (wall or 0)
        acc["cpu"] = acc.get("cpu", 0) + (cpu or 0)
for arm, t in total.items():
    judged = t["removed_right"] + t["removed_wrong"]
    print(f"| **all** | {t['frames']} | {t['label_remove']} | {arm} | {t['hit']} | {t['hit'] / max(1, t['label_remove']):.2f} | {t['run_removed']} | "
          f"{t['removed_right']} | {t['removed_wrong']} | {t['removed_unknown']} | {t['removed_right'] / max(1, judged):.3f} | {t['run_trash']} | "
          f"{t['run_blobs'] - t['run_removed']} | {t['wall']:.0f} | {t['cpu']:.0f} | |")
print()
for arm, t in total.items():
    print(f"{arm}: of {t['label_remove']} labelled removes, removed {t['hit']}, kept by the all classifier {t['miss_kept']}, "
          f"trashed by the pre-filter {t['miss_trashed']}, no blob {t['miss_undetected']}")
