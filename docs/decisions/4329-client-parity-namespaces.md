# 4329: the parity check refuses a whole-namespace interpolation

`i18n/client_parity.py` counts every key under an interpolated literal's fixed start as used. `"ui.\(…)"` in the Mac gui's outlier
table and `"ui.$…"` in the desktop's therefore marked every `ui.` key as used by both, and the check could not fail on one.

- An interpolation straight after a namespace (`"ui.…"`, `"tool.…"`, `"view_mode.…"`) is now an error naming the file. This covers
  every top-level namespace, not only the large ones, so there is no list of exceptions to maintain: write the keys out (a `switch`
  or an enum value). Deeper prefixes (`"tool.help.…"`) still count as uses.
- Comments are not scanned.
- A key built by appending to a variable (`"$prefix.all"`) is invisible to the check, so write those out too.
- Real differences are in `i18n/client-parity-allowlist.json`; a reason starting `gap:` is a missing feature, not an accepted one.
