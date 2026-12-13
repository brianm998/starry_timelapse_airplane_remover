# 2421 — Retry only transient failures

A retried flaky test or a real hang passes silently, so retries are narrowed: Gradle dependency downloads (429s, POM errors) are retried in the warm-up only, and a desktop Gherkin feature is re-run once only when it hung. Every pass on retry is named and counted. "Tests ran" checks hold measured floors (about 94% of a green run) and skip ceilings (about 2x), to be updated in `pr-gate.yml` when tests are deliberately removed. `.mason/mason.toml` is unchanged: its floors for StarCore and daemon were already measured, and MASON has no skip-ceiling key.
