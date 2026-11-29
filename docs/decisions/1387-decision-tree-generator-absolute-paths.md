# 1387 — decision_tree_generator finds StarDecisionTrees through absolute paths

`decision_tree_generator/Package.swift` builds its StarDecisionTrees `-I`, `-L` and archive paths from
`Context.packageDirectory`, under `release/<platform>`, the same way `cli/Package.swift` does. A relative
`../StarDecisionTrees/...` in `unsafeFlags` resolves against the Swift driver's working directory, and that
is the repo root under `swift build --package-path decision_tree_generator` (the suite's command). So it only
worked when the build happened to run from inside the package directory. The unused
`.package(name: "StarDecisionTrees")` dependency is dropped, as in cli: no target uses it as a product.

Kept from the base (task #1419, which landed the same fix in parallel with relative `debug/macos` paths): no
`-ld_classic` (the classic linker asserts in `dylibToOrdinal`), the archive passed once, and a test target
with a joined `-I<path>`. Alternative rejected: keeping the base's relative paths, because they depend on
the working directory.
