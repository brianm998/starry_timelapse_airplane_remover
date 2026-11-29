# 1419 — Horizon submission opt-in preference

- **One key, two values.** `horizonSubmissionPreference` is "ask" or "never". No key, or any other text, is
  "unset", so nothing is asked or sent until the user answers, and a value from a newer version does not make the
  file unreadable (the gui keeps it as text, not as an enum).
- **Never is the default button**, and Return and Esc answer it; a click outside does nothing. A stray key never
  opts in, and the question appears only once. Rejected: closing without an answer, which would ask again.
  Quitting with the question up leaves it unset.
- **Choosing in Preferences counts as answering.** Neither choice is selected while unset.
- **One gate.** The submission prompt calls `offer(prompt)`: "ask" runs it, "never" drops it, unset shows the
  question and runs it after "Ask each time". A second offer while the question is up replaces the held prompt.
- **The privacy link** is `PRIVACY.md` on `develop` on GitHub. Its text about submissions is #1417's.
