# star-desktop builds with Kotlin 2.5.0

2026-12-23, task #3639.

## Decision

The Kotlin JVM plugin and the Compose compiler plugin are 2.5.0. Compose stays at 1.7.3, which works with it, so Compose and
image loading were left alone. protobuf and the other dependencies are unchanged.

Kotlin 2.5.0 warns about unused return values. Where dropping the value is intended (best-effort `runCatching`, builder
setters), the code says so with `val _ = ...`. No warning is suppressed and the checker stays on.

The 7 `painterResource(String)` deprecation warnings remain; they go with the image-loading work.

## JDKs

The build JDK is still 21 (`.mason/scripts/desktop-java-home.sh`). JDK 25, which Kotlin 2.1.0 failed on (decision 3422), was
not tried with 2.5.0.
