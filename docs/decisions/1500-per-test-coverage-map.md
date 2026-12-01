# 1500 — A per-test coverage map for test impact selection

Task #1521. Format and use: docs/test-impact-map.md.

## Decision

1. One process per test class: `xcrun xctest -XCTest Module.Class` for the SwiftPM suites, one app launch for the gui,
   and for the desktop client a JVM per class (`forkEvery = 1`) with a JUnit Platform listener that dumps JaCoCo's data.
   A shared process would credit once-only initialisation to whichever class came first, and under-select.
2. The map is per suite, file → line ranges → classes, and keeps every repository source the suite ran, not only its
   own target's: a StarCore change can then select client tests too.
3. Unrun and unknown are different. Instrumented lines nobody ran carry an empty set; anything else is unknown.
4. Doubt selects more: failed, timed-out and profile-less classes are `incomplete` and always selected. A suite with
   no coverage, or with more than half its classes incomplete, writes no map.
5. A nightly MASON command schedule publishes to a fixed directory. The landing batch is left alone.
6. Developer tooling: no localization and no Kotlin twin. The desktop wiring exists only under `-Pstar.testimpact`.

## Consequences

The maps age between nightly runs, so a consumer must compare against `commit`. Coverage cannot see a test that reads
files as text, or a subprocess that was killed.
