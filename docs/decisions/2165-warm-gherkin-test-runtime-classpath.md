# 2165: warm the gherkinTest runtime classpath

Context: `Gherkin smoke / desktop (ubuntu-24.04)` stayed red on develop (run 48711338970): `:gherkinTest` failed with "Could not download junit-platform-launcher-1.10.1.jar"
(HTTP 429 from Maven Central on junit-platform-launcher/engine and jupiter-engine). The warm step only ran `generateProto compileKotlin compileGherkinTestKotlin`, which resolve
compile classpaths; the runtime-only jars are first resolved when the test task runs, after the retrying warm-up, where Gradle does not retry a 429.

Decision: a `resolveTestRuntimeClasspaths` task (inputs are the gherkinTest and test runtime classpaths, no action) is added to the warm script's default command, so those jars
are downloaded under the 30/60/90/120 s backoff. Build/CI tooling only; no product code, catalogue key or twin.
