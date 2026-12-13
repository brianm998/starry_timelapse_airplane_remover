# 2213 — Notices are generated per target and committed

Task #2468. Packages carry `COPYING` and `THIRD-PARTY-NOTICES.txt`.

Decision: licence texts are copied verbatim from local upstream checkouts into `third_party/licenses/` (a Source and
Version header on each). A python generator with a component/target table writes one notices file per package; the
outputs are committed so no packaging step (Xcode copy phase, Gradle, shell, NSIS) needs python, and a unit test fails
if they go stale. Reason: the gui must have the file in its bundle before signing, and the other packagers run on
different runners.

Limits: IPPICV is listed for every target (linked only in x86_64 builds); ICU and the JVM jars are named with pointers,
not full texts; Eigen's text is from 5.0.1 (identical MPL-2.0 for 3.4.0).
