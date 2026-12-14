# 2480 — Gherkin removal red: the Hough change, not the classifier state

Task #2742 (Gherkin/cli removal features red on develop on every OS; #2122 and #2305 named the same red).

## Finding

The brief assumed the 2305 revert of the table classifiers (e9a89b2bb) landed after the 2166 gate
re-measure. Git says otherwise: b29774494 (revert) and ac397305f (re-measure, pin 00090-1 dropped, collateral
limit 66,000) are both ancestors of 182f24dfd0, the last green Gherkin run (49037517889). So forests plus the
2166 gates were green. The shipped classifier state and the gates are consistent; nothing there changes.

Failing pins in 0a650509d (00083-2, 00092-3, 00082-3: "all groups decided keep") appeared in the range
182f24dfd0..0a650509d. The only commit there that changes classifier input features is 01b4a41d4, which replaced
the Kernel Hough Transform with cv::HoughLines on the blob mask. The forests were trained on KHT-derived
`lineLength`, `lineIntensityScore` and `linePixelScore`; different lines shift every score.

## Decision

Revert 01b4a41d4 (KHT returns). The earlier claim that HoughLines matches KHT was measured on the classifier
alone, not on the Gherkin gates. Retry only with re-measured pins and forests.

Why #2122 and #2305 did not hold: they addressed the table classifiers (superseded by 2162/2166 alignment);
this red has a separate, later cause. Not verified locally: CI (Gherkin full on develop) must show pinsFailed=0.
No Windows-specific code is involved (all OSes failed identically).
