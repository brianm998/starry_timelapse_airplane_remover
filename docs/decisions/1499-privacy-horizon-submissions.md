# 1499 — What PRIVACY.md says about horizon submissions

- **Describe what the code does**, not the ideal: GPS data is removed only where detected, other metadata can
  remain; the sequence folder name is sent as the scene name; neither client offers notes.
- **The licence is the app's own words** ("may be used to test and improve star; not published"). Changing them
  means changing `HorizonSubmissionPrompt.licence` in both clients, `ui.horizon_submission.licence` and
  PRIVACY.md together.
- **"Not published" is about images and masks.** An accepted sample's description (id, scene name, frame names,
  checksums, tags, scores) is committed in `horizon_test_bench/corpus/manifest.json` and
  `horizon_corpus/baseline.json`, which are public, so the policy says so.
- **AI coding assistants are listed** under Third Parties: nightly tasks point agents at result overlays.
- **Deletion is by id**, recommended by email because issues are public. Removing the files, test results, review
  item and list entry is manual work for the developer.
