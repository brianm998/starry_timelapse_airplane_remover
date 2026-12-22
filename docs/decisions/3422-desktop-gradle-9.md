# star-desktop builds with Gradle 9.9.4

2026-12-22, task #3637.

## Decision

The wrapper is Gradle 9.9.4. Every plugin at its present version works with it, so none was raised: Kotlin 2.1.0, Compose
1.7.3, protobuf 0.9.4. `Project.exec` became an injected `ExecOperations`, and the two `by tasks.registering` delegates became
`tasks.register(...)`. No distribution checksum is pinned, and the wrapper jar and scripts are unchanged.

## JDKs

Build with JDK 21 (what CI and MASON use; the build targets 21). Gradle 9.9.4 itself starts and configures the build on newer
JDKs, but `compileKotlin` still fails on JDK 25.0.3 and 27 (`IllegalArgumentException` naming the version, from the Kotlin
2.1.0 compiler). The JDK 25 failure of #2015 is therefore only fixed by a Kotlin upgrade, which is a separate task.

## What remains

Deprecation warnings still come from the Kotlin, protobuf and Compose plugins (none from our script); some become errors in
Gradle 10, so the plugins need upgrading before that move.
