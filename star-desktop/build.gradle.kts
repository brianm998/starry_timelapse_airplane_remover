import java.io.ByteArrayOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import com.google.protobuf.gradle.id
import org.jetbrains.compose.desktop.application.dsl.TargetFormat

plugins {
    kotlin("jvm") version "2.5.0"
    id("org.jetbrains.compose") version "1.7.3"
    id("org.jetbrains.kotlin.plugin.compose") version "2.5.0"
    id("com.google.protobuf") version "0.9.4"
}

group = "com.star.desktop"

// The app version is Config.latestVersion in StarCore, the same string `star --version` and the release
// tags use, so the installers can't drift from it. Read it from the source rather than hardcoding.
val starVersion: String = rootProject.file("../StarCore/Sources/StarCore/Config.swift").readText()
    .let { Regex("""static let latestVersion\s*=\s*"(\d+\.\d+\.\d+)"""").find(it)?.groupValues?.get(1) }
    ?: throw GradleException("could not read Config.latestVersion from StarCore/Sources/StarCore/Config.swift")
// jpackage on macOS rejects a leading 0 ("first number in an app-version cannot be zero"), so the
// dmg/pkg carry 1.<minor>.<patch> while the .exe/.deb use the real version.
val macPackageVersion: String = starVersion.split(".").let { v ->
    if (v[0] == "0") "1.${v[1]}.${v[2]}" else starVersion
}

version = starVersion

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_21)
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_21
    targetCompatibility = JavaVersion.VERSION_21
}

// The client's own build version, for the start screen's heading before the engine reports its own: a resource written from
// starVersion, so it is on the app's and the tests' classpaths alike (read by com.star.desktop.util.BuildInfo).
val generateBuildInfo = tasks.register("generateBuildInfo") {
    val outDir = layout.buildDirectory.dir("generated/buildinfo")
    val version = starVersion
    inputs.property("version", version)
    outputs.dir(outDir)
    doLast {
        val dir = outDir.get().asFile
        dir.mkdirs()
        File(dir, "star-version.txt").writeText(version)
    }
}

sourceSets {
    main {
        proto.srcDir("proto")
        resources.srcDir(generateBuildInfo)
    }
}

dependencies {
    implementation(compose.desktop.currentOs)
    implementation(compose.material3)

    // Proto messages only — NO gRPC plugin (transport is hand-rolled stdio framing).
    implementation("com.google.protobuf:protobuf-kotlin-lite:4.37.1")

    // Coroutines: core + Swing dispatcher (Compose Desktop runs on the AWT/Swing EDT).
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-swing:1.11.0")

    // JSON for client-local prefs (~/.star.userprefs.json) — the ONLY file the client serializes.
    implementation("com.google.code.gson:gson:2.15.0")

    testImplementation(kotlin("test"))
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.11.0")
    // Headless Compose tests of stateless dialogs (SpeedSharpnessDialogTest); the gherkinTest source set already uses it.
    testImplementation(compose.desktop.uiTestJUnit4)
}

// Generate protobuf-java-lite + protobuf-kotlin-lite extensions. No gRPC.
protobuf {
    protoc {
        artifact = "com.google.protobuf:protoc:4.37.1"
    }
    generateProtoTasks {
        all().forEach { task ->
            task.builtins {
                named("java") { option("lite") }
                id("kotlin") { option("lite") }
            }
        }
    }
}

// Developer ID identity for signing the macOS distribution (null → unsigned). Declared before the
// compose.desktop block so it resolves inside the nested nativeDistributions DSL.
val macSignIdentity: String? = (findProperty("star.sign.identity") as String?) ?: System.getenv("STAR_SIGN_IDENTITY")

// The names jpackage is given, both by the Compose plugin and by the DMG layout step below.
val appPackageName = "Star"
val appVendor = "Star"
val appDescription = "Star — Nighttime Timelapse Airplane Remover"

// Where a jpackage-capable JDK was named for packaging (null → the JDK running Gradle, as Compose does).
val jpackageJdk: String? = (findProperty("star.jpackage.jdk") as String?) ?: System.getenv("STAR_JPACKAGE_JDK")

compose.desktop {
    application {
        mainClass = "com.star.desktop.MainKt"
        // A ceiling on the client's own heap, which holds decoded previews and the label maps used to find the
        // outlier under the pointer. The JVM's default is a quarter of the machine's RAM, which on a big machine
        // lets a leak grow to tens of GB at the daemon's expense; this makes one an OutOfMemoryError instead.
        jvmArgs += listOf("-Xmx3g")
        // jpackage is absent from some JDKs used to run Gradle (notably the JetBrains Runtime that ships
        // with Android Studio). Point the packaging step at a full JDK (21+, with jpackage) without
        // changing the JVM used for compilation: -Pstar.jpackage.jdk=/path or STAR_JPACKAGE_JDK env.
        jpackageJdk?.let { javaHome = it }
        nativeDistributions {
            targetFormats(TargetFormat.Dmg, TargetFormat.Exe, TargetFormat.Deb)
            packageName = appPackageName
            packageVersion = starVersion
            description = appDescription
            vendor = appVendor
            // Bundle the native daemon (stard) + ffmpeg/ffprobe so the app is self-contained. The
            // `stageAppResources` task copies the host-OS binaries into app-resources/<os-arch>/ before
            // packaging; Compose merges that dir into the app and exposes it at runtime via the
            // `compose.application.resources.dir` system property. ffmpeg/ffprobe sit next to stard there,
            // so StarCore.ToolPaths (sibling-of-executable) resolves them with no daemon code change.
            appResourcesRootDir.set(layout.projectDirectory.dir("app-resources"))
            includeAllModules = true // the daemon-driving GUI loads classes reflectively; ship the full JDK module set
            // Same art as the macOS gui's gui/star/StarIcon.icon, converted to each OS's native format
            // (see packaging/README.md for how to regenerate). Without these, jpackage falls back to the
            // default Java/coffee-cup icon. star.icns is the pre-macOS-26 fallback; fixBundledBinaries also
            // compiles StarIcon.icon with actool into the .app (Assets.car + CFBundleIconName) for macOS 26.
            macOS {
                bundleID = "com.star.desktop"
                packageVersion = macPackageVersion
                // A MASON build's number is the bundle's CFBundleVersion; the version stays the file name's.
                System.getenv("STAR_BUILD_NUMBER")?.takeIf { it.isNotBlank() }?.let { packageBuildVersion = it }
                iconFile.set(project.file("packaging/star.icns"))
                // Optional Developer ID signing (off by default → an unsigned app image). Enable with
                // -Pstar.sign.identity="Developer ID Application: Name (TEAMID)" or STAR_SIGN_IDENTITY.
                // Signs the .app and its embedded native binaries (stard/ffmpeg/ffprobe) with the hardened
                // runtime; entitlements allow the JVM + unsigned-3rd-party tools to run (notarization is separate).
                if (!macSignIdentity.isNullOrBlank()) {
                    signing {
                        sign.set(true)
                        identity.set(macSignIdentity)
                    }
                    entitlementsFile.set(project.file("packaging/macos-entitlements.plist"))
                    runtimeEntitlementsFile.set(project.file("packaging/macos-entitlements.plist"))
                }
            }
            windows {
                iconFile.set(project.file("packaging/star.ico"))
                menu = true
                shortcut = true
                dirChooser = true
            }
            linux {
                iconFile.set(project.file("packaging/star.png"))
            }
        }
    }
}

// Host platform → the app-resources subdir Compose copies for this build (matches Compose's own naming).
val hostResourceDir: String = run {
    val os = System.getProperty("os.name").lowercase()
    val arch = System.getProperty("os.arch").lowercase()
    val a = if (arch.contains("aarch64") || arch.contains("arm")) "arm64" else "x64"
    when {
        os.contains("mac") || os.contains("darwin") -> "macos-$a"
        os.contains("win") -> "windows-$a"
        else -> "linux-$a"
    }
}

// The CPU architectures an executable file contains, read from its header (Mach-O, ELF or PE), or
// null if it is none of those. Same idea as StarCore's ToolPaths.problem(with:): an ffmpeg that cannot
// run on the machine it was packaged for is found here, not by a user whose video import then fails
// with "Bad CPU type in executable" -- which is what an x86_64-only ffmpeg did on every Apple silicon Mac.
fun executableArchitectures(file: File): List<String>? {
    val head = ByteArray(4096)
    val n = file.inputStream().use { it.read(head) }
    if (n < 8) return null
    fun u32(at: Int, big: Boolean): Long {
        if (at + 4 > n) return -1
        val b = (0 until 4).map { head[at + it].toLong() and 0xFF }
        return if (big) (b[0] shl 24) or (b[1] shl 16) or (b[2] shl 8) or b[3]
        else (b[3] shl 24) or (b[2] shl 16) or (b[1] shl 8) or b[0]
    }
    fun u16(at: Int, big: Boolean): Int {
        if (at + 2 > n) return -1
        val a = head[at].toInt() and 0xFF
        val b = head[at + 1].toInt() and 0xFF
        return if (big) (a shl 8) or b else (b shl 8) or a
    }
    fun machO(cpu: Long) = when (cpu) {
        0x0100000CL -> "arm64"; 0x01000007L -> "x86_64"; 0x00000007L -> "i386"; 0x0000000CL -> "arm"; else -> "unknown"
    }
    val magic = u32(0, true)
    if (magic == 0xCAFEBABEL || magic == 0xCAFEBABFL) { // universal Mach-O: big endian count, then {cputype, ...} records
        val count = u32(4, true).toInt()
        if (count <= 0 || count >= 32) return null
        val stride = if (magic == 0xCAFEBABEL) 20 else 32
        return (0 until count).map { machO(u32(8 + it * stride, true)) }
    }
    if (u32(0, false) == 0xFEEDFACFL || u32(0, false) == 0xFEEDFACEL) return listOf(machO(u32(4, false)))
    if (head[0].toInt() == 0x7F && head[1].toInt() == 0x45 && head[2].toInt() == 0x4C && head[3].toInt() == 0x46) {
        return when (u16(18, head[5].toInt() == 2)) { 0x3E -> listOf("x86_64"); 0xB7 -> listOf("arm64"); 0x03 -> listOf("i386"); 0x28 -> listOf("arm"); else -> listOf("unknown") }
    }
    if (head[0].toInt() == 0x4D && head[1].toInt() == 0x5A) {
        val pe = u32(0x3C, false).toInt()
        if (pe > 0 && pe + 6 <= n && head[pe].toInt() == 0x50 && head[pe + 1].toInt() == 0x45) {
            return when (u16(pe + 4, false)) { 0x8664 -> listOf("x86_64"); 0xAA64 -> listOf("arm64"); 0x014C -> listOf("i386"); else -> listOf("unknown") }
        }
    }
    return null
}

// Stage the native daemon + ffmpeg/ffprobe into app-resources/<os-arch>/ for the bundle.
//   stard:   -Pstard=<path>, else daemon/.build/release/stard, else daemon/.build/debug/stard
//   ffmpeg:  -Pffmpegdir=<dir>, else repo-root external_binaries/bin (git-ignored): `ffmpeg/build.sh --install`
//            leaves this machine's build of what CI ships (GPU encoders included) there. See ffmpeg/README.md.
// The staged ffmpeg and ffprobe must be built for the architecture this bundle is for.
tasks.register("stageAppResources") {
    group = "star"
    description = "Copy host-OS stard + ffmpeg/ffprobe into app-resources/<os-arch>/ for nativeDistributions bundling."
    // `run`/`runDistributable`/`prepareAppResources` also pull this in, and there the daemon is resolved at
    // runtime from the dev build tree — so a missing stard must NOT fail those. Only a real packaging task
    // (package*/createDistributable*) treats a missing daemon as fatal, to avoid silently shipping a daemon-less app.
    val packagingRequested = gradle.startParameter.taskNames.any {
        val t = it.substringAfterLast(':')
        t.startsWith("package") || t.startsWith("createDistributable") || t.startsWith("createRelease")
    }
    doLast {
        val isWin = hostResourceDir.startsWith("windows")
        val exe = if (isWin) ".exe" else ""
        val outDir = layout.projectDirectory.dir("app-resources/$hostResourceDir").asFile
        outDir.mkdirs()

        fun stage(src: File, name: String) {
            if (!src.exists()) { logger.warn("stageAppResources: $name not found at $src — skipping"); return }
            val dst = File(outDir, name)
            src.copyTo(dst, overwrite = true)
            dst.setExecutable(true, false)
            logger.lifecycle("stageAppResources: ${dst.relativeTo(projectDir)} (${src.length() / 1_000_000}MB)")
        }

        val stardName = "stard$exe"
        val stard = listOfNotNull(
            (findProperty("stard") as String?)?.let { file(it) },
            rootProject.file("../daemon/.build/release/$stardName"),
            rootProject.file("../daemon/.build/debug/$stardName"),
        ).firstOrNull { it.exists() }
        if (stard == null) {
            val msg = "stageAppResources: stard not found — build it (cd daemon && swift build -c release) or pass -Pstard=/path/to/$stardName. The bundle will contain NO daemon."
            if (packagingRequested) throw GradleException(msg)
            logger.warn("$msg (dev run resolves stard from the build tree, so continuing)")
            return@doLast
        }
        stage(stard, stardName)

        // StarCore's resources: the localization tables (and, on macOS, the tile classifier).
        // `swift build` leaves them beside the binary as StarCore_StarCore.resources (Linux,
        // Windows) or StarCore_StarCore.bundle (macOS). Shipping stard without them is what
        // killed the engine on users' machines: the first localized string (Daemon.Hello sets
        // the language) went through SwiftPM's Bundle.module, which fatalErrors when the bundle
        // is missing — and never fails on the build machine, because its fallback is the
        // absolute build path. Staged as `.resources` on every OS (StarCore.StarResources looks
        // for both names); a `.bundle` with no Info.plist inside a signed .app upsets codesign.
        val resourcesName = "StarCore_StarCore.resources"
        val resourcesDst = File(outDir, resourcesName)
        resourcesDst.deleteRecursively()
        val resourcesSrc = listOf("resources", "bundle")
            .map { File(stard.parentFile, "StarCore_StarCore.$it") }
            .firstOrNull { File(it, "Localizations").isDirectory }
        if (resourcesSrc == null) {
            val msg = "stageAppResources: StarCore_StarCore.{resources,bundle} not found beside $stard — the bundled engine would run without its localization tables."
            if (packagingRequested) throw GradleException(msg)
            logger.warn(msg)
        } else {
            resourcesSrc.copyRecursively(resourcesDst, overwrite = true)
            logger.lifecycle("stageAppResources: ${resourcesDst.relativeTo(projectDir)} (from $resourcesSrc)")
        }

        // On Windows stard.exe is dynamically linked against the Swift runtime (and the MSVC C++
        // runtime), which a user's machine does not have. Without these DLLs next to the exe the
        // loader kills it at startup (0xC0000135) before it can print anything, and the client just
        // shows "engine stopped". The CLI zip bundles them for the same reason (release_windows.sh).
        if (isWin) {
            val swiftDirs = LinkedHashSet<File>()
            System.getenv("PATH").orEmpty().split(File.pathSeparatorChar)
                .filter { it.isNotBlank() }.map { File(it) }.forEach { swiftDirs += it }
            System.getenv("SDKROOT")?.let { swiftDirs += File(it, "usr/bin") }
            // Only directories that actually hold the Swift runtime; the same lists the CLI script uses,
            // plus Foundation & friends, which stard imports but the CLI glob (swift*.dll) misses.
            fun wanted(n: String): Boolean {
                val l = n.lowercase()
                return l.endsWith(".dll") && (l.startsWith("swift") || l.startsWith("_") || "foundation" in l ||
                    l == "blocksruntime.dll" || l == "dispatch.dll" || l == "synchronization.dll" ||
                    l.startsWith("msvcp") || l.startsWith("vcruntime") || l.startsWith("concrt") ||
                    l.startsWith("vcomp") || l.startsWith("ucrtbase"))
            }
            val copied = HashSet<String>()
            swiftDirs.filter { File(it, "swiftCore.dll").exists() }.forEach { dir ->
                dir.listFiles()?.filter { it.isFile && wanted(it.name) }?.forEach { dll ->
                    if (copied.add(dll.name.lowercase())) stage(dll, dll.name)
                }
            }
            if (File(outDir, "swiftCore.dll").exists().not()) {
                val msg = "stageAppResources: swiftCore.dll not found on PATH/SDKROOT — the Windows bundle would not start (\"engine stopped\"). Run from a Swift toolchain shell."
                if (packagingRequested) throw GradleException(msg) else logger.warn(msg)
            }
            // MSVC runtime fallback if the toolchain dir didn't carry it.
            val sys32 = File(System.getenv("SystemRoot") ?: "C:\\Windows", "System32")
            listOf("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll", "concrt140.dll")
                .filter { copied.add(it) }.forEach { stage(File(sys32, it), it) }
        }

        val ffDir = (findProperty("ffmpegdir") as String?)?.let { file(it) } ?: rootProject.file("../external_binaries/bin")
        stage(File(ffDir, "ffmpeg$exe"), "ffmpeg$exe")
        stage(File(ffDir, "ffprobe$exe"), "ffprobe$exe")
        // ffmpeg is GPL here (it contains x264 and x265): its licence and where its source is go with it.
        stage(File(ffDir, "LICENSE-ffmpeg.txt"), "LICENSE-ffmpeg.txt")
        stage(File(ffDir, "BUILDINFO.txt"), "ffmpeg-BUILDINFO.txt")
        // star's own licence (GPL-3) and the licences of everything bundled. The notices file is generated by
        // scripts/third-party-notices.py, committed under third_party/notices/ and kept current by
        // scripts/test_third_party_notices.py. Missing either one fails the build.
        val noticeTarget = when {
            hostResourceDir.startsWith("windows") -> "desktop-windows"
            hostResourceDir.startsWith("macos") -> "desktop-macos"
            else -> "desktop-linux"
        }
        for ((src, name) in listOf(
            rootProject.file("../COPYING") to "COPYING",
            rootProject.file("../third_party/notices/$noticeTarget.txt") to "THIRD-PARTY-NOTICES.txt",
        )) {
            if (!src.exists()) throw GradleException("stageAppResources: $src is missing; every package must carry its licences")
            stage(src, name)
        }

        // The bundle is for the host this build runs on (see hostResourceDir). A tool for another
        // architecture would package without complaint and fail on the first video the user opens.
        val hostArch = if (hostResourceDir.endsWith("arm64")) "arm64" else "x86_64"
        for (name in listOf("ffmpeg$exe", "ffprobe$exe")) {
            val staged = File(outDir, name)
            if (!staged.exists()) continue
            val archs = executableArchitectures(staged)
            if (archs != null && hostArch !in archs) {
                val msg = "stageAppResources: $name is built for ${archs.joinToString()}, but this bundle is for $hostArch " +
                    "(app-resources/$hostResourceDir). Build the right one with ffmpeg/build.sh --install, or point -Pffmpegdir at it."
                if (packagingRequested) throw GradleException(msg)
                logger.warn("$msg (not packaging, so continuing)")
            }
        }

        // Decorative initial-screen background video — same asset the macOS gui bundles from
        // gui/videos (see its .gitignore entry: too large for git, fetched from the `ci-assets`
        // GitHub Release). Purely cosmetic, so unlike stard above, a missing file never fails
        // the build — IntroVideoBackground just shows nothing.
        val introVideoName = "11_30_2024-fx3-aurora-topaz-star.mp4"
        val introVideo = listOfNotNull(
            (findProperty("introvideo") as String?)?.let { file(it) },
            rootProject.file("../gui/videos/$introVideoName"),
        ).firstOrNull { it.exists() }
        if (introVideo != null) {
            File(outDir, "videos").mkdirs()
            stage(introVideo, "videos/$introVideoName")
        } else {
            logger.lifecycle("stageAppResources: $introVideoName not found — initial screen will show no background video")
        }
    }
}

// Compose's prepareAppResources copies app-resources into the image; stage the binaries first.
tasks.matching { it.name == "prepareAppResources" }.configureEach { dependsOn("stageAppResources") }

// Always launch the dev app against a RELEASE daemon. Debug Swift runs the StarCore image pipeline
// ~5-10x slower, and no debugger is ever attached to stard under the Kotlin client, so `run`/`smoke`
// compile the daemon in release first. Incremental: a near no-op when the daemon source is unchanged.
// Lenient: if the Swift toolchain or the daemon's native deps (opencv/StarDecisionTrees — present only
// in a full checkout) are unavailable, warn and continue; DaemonProcess.resolveStardBinary then falls
// back to any existing stard. CI builds release separately (kotlin-client.yml); packaging bundles the
// release binary via stageAppResources (which already prefers .build/release over .build/debug).
tasks.register("buildStardRelease") {
    group = "star"
    description = "Compile the stard daemon in release mode (the fast path) before a dev launch."
    val daemonDir = rootProject.file("../daemon")
    val repoRoot = rootProject.file("..")
    val releaseBin = File(daemonDir, ".build/release/${if (hostResourceDir.startsWith("windows")) "stard.exe" else "stard"}")
    // Up-to-date check: SwiftPM's own scan is slow (~50s) even when nothing changed, so let GRADLE
    // decide whether to invoke it. Inputs = every LOCAL Swift source the daemon compiles (itself + the
    // StarCore/StarCpp/logging path-deps) + the manifest/lockfile (external dep versions). opencv and
    // StarDecisionTrees are immutable prebuilt artifacts, so they're intentionally not tracked.
    inputs.files(
        File(daemonDir, "Package.swift"),
        File(daemonDir, "Package.resolved"),
        fileTree(File(daemonDir, "Sources")),
        fileTree(File(repoRoot, "StarCore/Sources")),
        fileTree(File(repoRoot, "StarCpp/Sources")),
        fileTree(File(repoRoot, "logging/Sources")),
    ).withPropertyName("swiftSources")
    outputs.file(releaseBin).withPropertyName("stardReleaseBinary")
    onlyIf { File(daemonDir, "Package.swift").exists() }
    doLast {
        try {
            val code = ProcessBuilder("swift", "build", "-c", "release")
                .directory(daemonDir).inheritIO().start().waitFor()
            if (code == 0) logger.lifecycle("buildStardRelease: stard release ready ($releaseBin)")
            else logger.warn("buildStardRelease: `swift build -c release` exited $code — using any existing stard")
        } catch (e: Exception) {
            logger.warn("buildStardRelease: could not run `swift` (${e.message}) — using any existing stard")
        }
    }
}

// `run` (Compose dev launch — resolves stard from the build tree) always uses a release daemon.
tasks.matching { it.name == "run" }.configureEach { dependsOn("buildStardRelease") }

// Project.exec is gone in Gradle 9; a task action runs processes through an injected ExecOperations.
interface InjectedExecOps {
    @get:Inject val execOps: ExecOperations
}

// jpackage copies appResources as DATA: it strips the execute bit and does not code-sign them. So after the
// app image is built, restore +x on the bundled binaries and (when signing) codesign each with the hardened
// runtime + entitlements, then re-seal the .app. Without this the shipped app can't spawn the daemon, and a
// signed/notarized build would be rejected for unsigned nested executables. (macOS-only; no-op elsewhere.)
tasks.register("fixBundledBinaries") {
    group = "star"
    description = "chmod +x and codesign the bundled stard/ffmpeg/ffprobe inside the built .app, then re-seal it."
    val execOps = objects.newInstance<InjectedExecOps>().execOps
    doLast {
        val id = macSignIdentity
        val ent = layout.projectDirectory.file("packaging/macos-entitlements.plist").asFile
        val apps = layout.buildDirectory.dir("compose/binaries").get().asFile.listFiles().orEmpty()
            .flatMap { File(it, "app").listFiles().orEmpty().toList() }
            .filter { it.name.endsWith(".app") }
        // Linux (and Windows) app images are plain directories, not .app bundles. jpackage strips +x from
        // the bundled binaries there too (the Linux .deb shipped an unrunnable stard — see fix-deb-modes.sh
        // for the installer itself); fix the image so `Star --self-test` and createDistributable output work.
        File(layout.buildDirectory.get().asFile, "compose/binaries").listFiles().orEmpty()
            .flatMap { File(it, "app").listFiles().orEmpty().toList() }
            .filter { !it.name.endsWith(".app") && it.isDirectory }
            .forEach { image ->
                image.walkTopDown().filter { it.isDirectory && it.path.replace('\\', '/').endsWith("app/resources") }.forEach { res ->
                    listOf("stard", "ffmpeg", "ffprobe").map { File(res, it) }.filter { it.exists() }.forEach { it.setExecutable(true, false) }
                }
            }
        if (apps.isEmpty()) { logger.info("fixBundledBinaries: no .app under build/compose/binaries (not a macOS build)"); return@doLast }
        for (app in apps) {
            val resDir = File(app, "Contents/app/resources")
            // The macOS 26 icon: actool compiles the Icon Composer bundle into Assets.car, which jpackage cannot
            // do. Before any codesign, so the re-seal below covers it.
            val iconBundle = rootProject.file("../gui/star/StarIcon.icon")
            val onCi = !System.getenv("CI").isNullOrBlank()
            // Best-effort everywhere: hosted macos-15 runners' ibtoold crashes on Icon Composer bundles
            // (docs/decisions/0652, 0688). Retry once, then ship star.icns only rather than fail the installer.
            val res = File(app, "Contents/Resources")
            var compiled = false
            var lastOutput = ""
            for (attempt in 1..2) {
                val tmp = File.createTempFile("star-icon", ".plist")
                try {
                    val out = ByteArrayOutputStream()
                    val r = try {
                        execOps.exec {
                            commandLine("xcrun", "actool", iconBundle.absolutePath, "--compile", res.absolutePath, "--platform", "macosx",
                                "--minimum-deployment-target", "13.0", "--app-icon", "StarIcon", "--output-partial-info-plist", tmp.absolutePath)
                            standardOutput = out; errorOutput = out; isIgnoreExitValue = true
                        }.exitValue
                    } catch (e: Exception) { out.write("exec failed: ${e.message}".toByteArray()); -1 }
                    if (r == 0 && File(res, "Assets.car").exists()) { compiled = true; break }
                    lastOutput = out.toString()
                    File(res, "Assets.car").delete()
                    logger.warn("fixBundledBinaries: actool attempt $attempt failed ($r) for ${app.name}")
                } finally { tmp.delete() }
            }
            if (compiled) {
                try {
                    // Keep CFBundleIconFile (jpackage's star.icns) as the fallback below macOS 26.
                    val plist = File(app, "Contents/Info.plist").absolutePath
                    val pb = "/usr/libexec/PlistBuddy"
                    val set = execOps.exec { commandLine(pb, "-c", "Set :CFBundleIconName StarIcon", plist); isIgnoreExitValue = true }
                    if (set.exitValue != 0) execOps.exec { commandLine(pb, "-c", "Add :CFBundleIconName string StarIcon", plist) }
                    logger.lifecycle("fixBundledBinaries: compiled StarIcon.icon into ${app.name}")
                } catch (e: Exception) {
                    File(res, "Assets.car").delete()
                    logger.warn("fixBundledBinaries: could not set CFBundleIconName in ${app.name} (${e.message}); keeping star.icns only")
                }
            } else {
                val errLines = lastOutput.lines().filter { it.contains("error", true) || it.contains("ibtoold", true) }.take(10)
                logger.warn("fixBundledBinaries: macOS 26 icon not compiled for ${app.name}; keeping star.icns only\n" + errLines.joinToString("\n"))
                if (onCi) println("::warning::fixBundledBinaries: macOS 26 icon not compiled, shipping star.icns only")
            }
            val bins = listOf("stard", "ffmpeg", "ffprobe").map { File(resDir, it) }.filter { it.exists() }
            if (bins.isEmpty()) continue
            bins.forEach { it.setExecutable(true, false) }
            if (!id.isNullOrBlank()) {
                // Sign nested executables first, then re-seal the bundle (signing inner code invalidates the outer seal).
                bins.forEach { bin ->
                    execOps.exec { commandLine("codesign", "--force", "--options", "runtime", "--timestamp", "--entitlements", ent.absolutePath, "--sign", id, bin.absolutePath) }
                }
                execOps.exec { commandLine("codesign", "--force", "--options", "runtime", "--timestamp", "--entitlements", ent.absolutePath, "--sign", id, app.absolutePath) }
                logger.lifecycle("fixBundledBinaries: signed ${bins.size} bundled binaries + re-sealed ${app.name}")
            } else {
                logger.lifecycle("fixBundledBinaries: chmod +x ${bins.size} bundled binaries in ${app.name} (unsigned build)")
            }
        }
    }
}
// Run the fixup right after the app image is assembled, including when it's a step of package* (which build
// the .app then wrap it). finalizedBy ensures it runs even when createDistributable is up-to-date.
tasks.matching { it.name == "createDistributable" || it.name == "createReleaseDistributable" }
    .configureEach { finalizedBy("fixBundledBinaries") }
// package*/dmg/exe/deb wrap the .app into an installer — they must run AFTER the fixup, not race the finalizer.
tasks.matching { it.name.startsWith("package") }.configureEach { mustRunAfter("fixBundledBinaries") }

// The DMG's background and Finder layout: packaging/dmg/ (generated by art/export.py from BR-7a) as jpackage's
// --resource-dir. The Compose plugin's own `jpackageResources` is a read-only Provider of a directory it empties
// inside the task, and a --resource-dir in `freeArgs` comes before the plugin's, which wins. So once
// package*Dmg has made its .dmg, run jpackage again over the same built (and signed) .app and replace it.
// Any failure keeps Compose's .dmg, with jpackage's default layout, and warns.
if (System.getProperty("os.name").lowercase().contains("mac")) {
    listOf(
        Triple("fixDmgLayout", "packageDmg", "main"),
        Triple("fixReleaseDmgLayout", "packageReleaseDmg", "main-release"),
    ).forEach { (fixName, packageTask, variant) ->
        tasks.register(fixName) {
            group = "star"
            description = "Rebuild the .dmg of $packageTask with the background and Finder layout in packaging/dmg."
            val execOps = objects.newInstance<InjectedExecOps>().execOps
            val binaries = layout.buildDirectory.dir("compose/binaries/$variant")
            val work = layout.buildDirectory.dir("tmp/$fixName")
            val resources = layout.projectDirectory.dir("packaging/dmg")
            val jpackage = File(jpackageJdk ?: System.getProperty("java.home"), "bin/jpackage")
            val name = appPackageName
            val vendor = appVendor
            val summary = appDescription
            val version = macPackageVersion
            // A finalizer also runs when the task it follows failed: there is then no .dmg to redo.
            val graph = gradle.taskGraph
            onlyIf { graph.allTasks.none { it.name == packageTask && it.state.failure != null } }
            doLast {
                val temp = work.get().asFile
                try {
                    val dmg = binaries.get().dir("dmg").asFile.listFiles { f -> f.name.endsWith(".dmg") }?.singleOrNull()
                        ?: throw GradleException("no single .dmg in ${binaries.get().dir("dmg").asFile}")
                    val app = binaries.get().dir("app/$name.app").asFile
                    temp.deleteRecursively()
                    temp.mkdirs()
                    val out = ByteArrayOutputStream()
                    val exit = execOps.exec {
                        commandLine(
                            jpackage.absolutePath, "-J-Duser.language=en", "--type", "dmg", "--app-image", app.absolutePath,
                            "--name", name, "--app-version", version, "--vendor", vendor, "--description", summary,
                            "--resource-dir", resources.asFile.absolutePath, "--dest", temp.absolutePath, "--verbose",
                        )
                        standardOutput = out
                        errorOutput = out
                        isIgnoreExitValue = true
                    }.exitValue
                    val log = out.toString()
                    logger.lifecycle(log)
                    val built = temp.listFiles { f -> f.name.endsWith(".dmg") }?.singleOrNull()
                    if (exit != 0 || built == null) throw GradleException("jpackage exited $exit")
                    // jpackage silently uses its default for a resource whose file name it does not look for.
                    listOf("dmg background", "DMG setup script").forEach { resource ->
                        if ("Using custom package resource [$resource]" !in log) {
                            logger.warn("star: jpackage did not take the $resource from ${resources.asFile}")
                        }
                    }
                    Files.move(built.toPath(), dmg.toPath(), StandardCopyOption.REPLACE_EXISTING)
                } catch (e: Exception) {
                    logger.warn("star: DMG layout not applied by $fixName (${e.message}); keeping jpackage's default layout")
                } finally {
                    temp.deleteRecursively()
                }
            }
        }
        tasks.matching { it.name == packageTask }.configureEach { finalizedBy(fixName) }
    }
}

// The .deb itself: jpackage writes the bundled binaries into it as non-executable data, so the installed
// app cannot start its engine. Re-pack it with the right modes straight after packageDeb.
tasks.register<Exec>("fixDebModes") {
    group = "star"
    description = "Re-pack the built .deb so the bundled stard/ffmpeg/ffprobe are executable."
    val debDir = layout.buildDirectory.dir("compose/binaries/main/deb")
    val script = layout.projectDirectory.file("packaging/fix-deb-modes.sh")
    isIgnoreExitValue = false
    doFirst {
        val deb = debDir.get().asFile.listFiles { f -> f.name.endsWith(".deb") }?.firstOrNull()
            ?: throw GradleException("fixDebModes: no .deb in ${debDir.get().asFile}")
        commandLine("bash", script.asFile.absolutePath, deb.absolutePath)
    }
    onlyIf { !System.getProperty("os.name").lowercase().contains("win") }
}
tasks.matching { it.name == "packageDeb" || it.name == "packageReleaseDeb" }.configureEach { finalizedBy("fixDebModes") }

// ---------------------------------------------------------------------------
// Single localization source of truth.
//
// StarCore/Sources/StarCore/Resources/Localizations is authoritative for every user-visible
// string in every client — the Swift side loads it from its SwiftPM resource bundle, and we
// copy the same JSON tables into this jar at /i18n/ rather than keeping a second copy in git.
// Same reasoning as syncProto below: two copies of a contract drift, one does not.
//
// A checkout without StarCore (the Kotlin client can be built standalone) just gets no tables
// and falls back to showing keys, which is loud enough to notice and not a build failure.
// ---------------------------------------------------------------------------
val localizationsDir = rootProject.file("../StarCore/Sources/StarCore/Resources/Localizations")

tasks.named<ProcessResources>("processResources") {
    if (localizationsDir.isDirectory) {
        from(localizationsDir) {
            into("i18n")
            include("*.json")
        }
    } else {
        logger.warn("processResources: no localization tables at $localizationsDir — " +
                        "the UI will render string keys instead of text")
    }
}

// MASON reads a suite's results_file as one literal path (no glob), so merge the per-class TEST-*.xml into one <testsuites> file.
// finalizedBy: runs even when a test fails, which is when the verdict matters most.
val mergeTestResults = tasks.register("mergeTestResults") {
    val dir = layout.buildDirectory.dir("test-results/test")
    val out = layout.buildDirectory.file("test-results/test-all.xml")
    doLast {
        val files = dir.get().asFile.listFiles { f -> f.name.startsWith("TEST-") && f.name.endsWith(".xml") }?.sortedBy { it.name } ?: emptyList()
        val body = files.joinToString("\n") { it.readText().replace(Regex("^\\s*<\\?xml[^>]*\\?>"), "").trim() }
        out.get().asFile.writeText("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<testsuites>\n$body\n</testsuites>\n")
    }
}

tasks.test {
    finalizedBy(mergeTestResults)
    useJUnitPlatform()
    // Print the failure message: the layout and no-hard-coded-strings tests list the offending labels and `file:line: "text"`s in it, and
    // without this the CI log shows only the assertion line.
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
    // Forward integration-test opt-ins to the test JVM (InteropIntegrationTest no-ops without them).
    for (k in listOf("star.it.config", "star.it.seq", "star.it.process", "star.stard.path", "star.render.dump")) {
        System.getProperty(k)?.let { systemProperty(k, it) }
    }
    // Every daemon a test starts finds (and clears) the run markers in its own directory, never the ones a real run left in the user's
    // application support: a test that wants a killed run to report writes its marker here.
    environment("STAR_RUN_MARKER_DIR", layout.buildDirectory.dir("run-markers").get().asFile.absolutePath)
    // The Layer 0 checks (gherkin/ui, plans/GUI_CLIENT_PARITY_PLAN.md §6.2) read the shared expectations and the catalogue from outside this
    // project: without these inputs a change to one of those files leaves the tests "up to date" and unrun.
    val sharedRoot = rootProject.file("..")
    inputs.files(
        fileTree(File(sharedRoot, "gherkin/ui")),
        fileTree(File(sharedRoot, "StarCore/Sources/StarCore/Resources/Localizations")),
    )
    // Never "up to date": a skipped task writes no results, and a check that reads build/test-results/test/*.xml after the run (MASON's
    // test-desktop suite) then finds only an earlier run's files and calls the suite red. Unchanged inputs still come FROM-CACHE, which
    // rewrites the XML, so this costs a cache restore, not a test run.
    outputs.upToDateWhen { false }
}

// Line coverage for scripts/ci/coverage.sh (docs/test-coverage.md): `test jacocoTestReport -Pstar.coverage`. Applied only
// with the property, so an ordinary `test` runs without the JaCoCo agent. The generated protobuf classes are left out.
if (project.hasProperty("star.coverage")) {
    apply(plugin = "jacoco")
    configure<JacocoPluginExtension> { toolVersion = "0.8.12" }
    tasks.named<JacocoReport>("jacocoTestReport") {
        dependsOn(tasks.test)
        reports.xml.required.set(true)
        classDirectories.setFrom(sourceSets.main.get().output.classesDirs.asFileTree.matching { exclude("com/star/proto/**") })
    }
}

// Per-class coverage for scripts/ci/test_impact_map.py (docs/test-impact-map.md). Only with `-Pstar.testimpact`: an
// ordinary `test` has no agent, no listener and no forking per class.
//   test --rerun -Pstar.testimpact            writes <class>.exec as each test class finishes
//   testImpactExport -Pstar.testimpact        turns each into <class>.lcov
// Both into build/test-impact, or -Pstar.testimpact.dir=<dir>. The run's test results and reports go under <dir>/results:
// Gradle runs the classes that failed last time first, so a failure here must not reorder a later ordinary `test`.
if (project.hasProperty("star.testimpact")) {
    apply(plugin = "jacoco")
    configure<JacocoPluginExtension> { toolVersion = "0.8.12" }
    val testImpact = sourceSets.create("testImpact")
    dependencies {
        "testImpactCompileOnly"("org.junit.platform:junit-platform-launcher:1.10.1")
        "testImpactImplementation"("org.jacoco:org.jacoco.core:0.8.12")
        // The Compose compiler plugin runs on every source set and refuses one without the runtime.
        "testImpactCompileOnly"(compose.runtime)
    }
    val impactDir = (findProperty("star.testimpact.dir") as String?)?.let { file(it) }
        ?: layout.buildDirectory.dir("test-impact").get().asFile
    tasks.test {
        // The listener's classes and its ServiceLoader entry only: JaCoCo core is the exporter's.
        classpath += testImpact.output
        // A JVM per test class, so each class is credited with everything it runs, once-only initialisers too.
        setForkEvery(1L)
        binaryResultsDirectory.set(File(impactDir, "results/binary"))
        reports.junitXml.outputLocation.set(File(impactDir, "results/xml"))
        reports.html.outputLocation.set(File(impactDir, "results/html"))
        systemProperty("star.testimpact.dir", impactDir.absolutePath)
        configure<JacocoTaskExtension> { includes = listOf("com.star.*") }
    }
    tasks.register<JavaExec>("testImpactExport") {
        group = "verification"
        description = "Turn each test class's JaCoCo data into lcov."
        dependsOn("classes")
        mustRunAfter(tasks.test)
        mainClass.set("com.star.desktop.testimpact.ExportPerClassCoverageKt")
        classpath = testImpact.runtimeClasspath
        val classes = sourceSets.main.get().output.classesDirs
        argumentProviders.add(CommandLineArgumentProvider { listOf(impactDir.absolutePath) + classes.files.map { it.absolutePath } })
    }
}

// The Gherkin desktop tests (gherkin/features/*.feature, tagged @desktop): a `gherkinTest` source set of generated test entry points
// plus a hand-written runner that drives the real Compose root (StarApp) offscreen against a real stard. Kept OUT of `./gradlew test`
// on purpose: the build-test matrix job runs that on ubuntu/windows with no stard. Run it with
//   ./gradlew gherkinTest [-Pstar.stard.path=/abs/path/to/stard]
// (without the property the usual resolution applies: STARD_PATH, then ../daemon/.build/release/stard).
val gherkinTestSourceSet: SourceSet = sourceSets.create("gherkinTest") {
    compileClasspath += sourceSets.main.get().output + configurations.testCompileClasspath.get()
    runtimeClasspath += output + compileClasspath + configurations.testRuntimeClasspath.get()
}
dependencies {
    "gherkinTestImplementation"(compose.desktop.uiTestJUnit4)
    "gherkinTestImplementation"(kotlin("test"))
}
configurations[gherkinTestSourceSet.implementationConfigurationName].extendsFrom(configurations.implementation.get())
configurations[gherkinTestSourceSet.runtimeOnlyConfigurationName].extendsFrom(configurations.runtimeOnly.get())

tasks.register<Test>("gherkinTest") {
    group = "verification"
    description = "Run the Gherkin @desktop features against the real Compose UI and a real stard."
    testClassesDirs = gherkinTestSourceSet.output.classesDirs
    classpath = gherkinTestSourceSet.runtimeClasspath
    useJUnitPlatform()
    // Compose UI tests render offscreen: no Xvfb on Linux.
    systemProperty("java.awt.headless", "true")
    systemProperty("star.repo.root", rootProject.projectDir.parentFile.absolutePath)
    // The test-data cache (see test_data/fetch.sh): $STAR_TEST_DATA, else <repo>/.test-data (resolved by the runner).
    System.getenv("STAR_TEST_DATA")?.takeIf { it.isNotEmpty() }?.let { systemProperty("star.test.data", it) }
    (findProperty("star.stard.path") as String? ?: System.getProperty("star.stard.path"))?.let { systemProperty("star.stard.path", it) }
    environment("STAR_RUN_MARKER_DIR", layout.buildDirectory.dir("run-markers").get().asFile.absolutePath)
    // A marker left by an interrupted run makes the next stard raise a "previous run crashed" alert over the UI, which swallows every click.
    doFirst { layout.buildDirectory.dir("run-markers").get().asFile.deleteRecursively() }
    // Placeholder overrides (STAR_GHERKIN_<NAME>) pass through the environment as they are.
    // Never up to date: the point is to run the real engine again.
    outputs.upToDateWhen { false }
    testLogging {
        events("passed", "failed", "skipped")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}

// Resolves (downloads) the test runtime classpaths without running a test: the junit launcher/engine jars are otherwise first fetched when
// a test task executes, after CI's retrying warm-up (scripts/ci/gradle-warm-retry.sh) is over.
tasks.register("resolveTestRuntimeClasspaths") {
    group = "verification"
    description = "Download the test and gherkinTest runtime classpaths (no tests run)."
    inputs.files(gherkinTestSourceSet.runtimeClasspath, sourceSets["test"].runtimeClasspath)
    doLast {}
}

// Headless engine smoke harness (no spaces in any property value — Gradle's CLI parser otherwise
// mistakes a second word for a task name):
//   ./gradlew smoke -Pseq="/abs/seq"                  # open + Hello + frame 0
//   ./gradlew smoke -Pseq="/abs/seq" -Pmode=process   # also process frames 0..2, confirm previews
tasks.register<JavaExec>("smoke") {
    group = "star"
    description = "Run the headless engine smoke harness against a real stard."
    dependsOn("buildStardRelease") // run the harness against a release daemon, not a slow debug one
    mainClass.set("com.star.desktop.tools.SmokeHarness")
    classpath = sourceSets["main"].runtimeClasspath
    if (project.hasProperty("seq")) {
        val a = mutableListOf(project.property("seq") as String)
        if (project.hasProperty("mode")) a.add(project.property("mode") as String)
        args(a)
    }
}

// End-to-end self-test against a real stard (the same checks `Star --self-test` runs in an
// installed app; see EngineSelfTest). Exits non-zero on any failure.
//   ./gradlew selfTest                                   # engine + Hello + localization only
//   ./gradlew selfTest -Pseq="/abs/seq" -Pprocess -Pexport -Pvideo="/abs/clip.mp4"
// -Pexport renders the processed frames to a video, so it needs ffmpeg beside stard: a
// development stard (daemon/.build/release) has none, so put ffmpeg and ffprobe there first.
tasks.register<JavaExec>("selfTest") {
    group = "star"
    description = "Run the end-to-end engine self-test against a real stard."
    dependsOn("buildStardRelease")
    mainClass.set("com.star.desktop.tools.EngineSelfTest")
    classpath = sourceSets["main"].runtimeClasspath
    val a = mutableListOf<String>()
    if (project.hasProperty("process")) a.add("--process")
    if (project.hasProperty("export")) a.add("--export")
    (findProperty("video") as String?)?.let { a.addAll(listOf("--video", it)) }
    (findProperty("scratch") as String?)?.let { a.addAll(listOf("--scratch", it)) }
    (findProperty("seq") as String?)?.let { a.add(it) }
    args(a)
}

// ---------------------------------------------------------------------------
// Single proto source of truth.
//
// daemon/proto/star.proto is authoritative for wire content. Our copy differs
// ONLY by the two java_* options codegen needs. `syncProto` regenerates our copy
// from the daemon's; `checkProtoSync` (wired into `check`) fails the build if the
// two ever drift in message/field/enum content, so the wire contract can't rot.
// ---------------------------------------------------------------------------
val daemonProto = rootProject.file("../daemon/proto/star.proto")
val localProto = rootProject.file("proto/star.proto")

fun strippedProtoLines(file: File): List<String> =
    file.readLines().filterNot {
        val t = it.trim()
        t.startsWith("option java_package") || t.startsWith("option java_multiple_files")
    }

tasks.register("syncProto") {
    group = "star"
    description = "Regenerate proto/star.proto from the authoritative daemon copy (adds java_* options)."
    onlyIf { daemonProto.exists() }
    doLast {
        val header = "option swift_prefix = \"Star_V1_\";"
        val out = StringBuilder()
        for (line in daemonProto.readLines()) {
            out.appendLine(line)
            if (line.trim() == header) {
                out.appendLine("option java_package = \"com.star.proto\";")
                out.appendLine("option java_multiple_files = true;")
            }
        }
        localProto.writeText(out.toString())
        println("Synced ${localProto.relativeTo(rootProject.projectDir)} from ${daemonProto.absolutePath}")
    }
}

tasks.register("checkProtoSync") {
    group = "verification"
    description = "Fail if proto/star.proto drifts from the authoritative daemon copy (ignoring java_* options)."
    onlyIf { daemonProto.exists() }
    doLast {
        val a = strippedProtoLines(localProto)
        val b = daemonProto.readLines()
        if (a != b) {
            throw GradleException(
                "proto drift detected between proto/star.proto and ${daemonProto.absolutePath}. " +
                    "Run ./gradlew syncProto to reconcile."
            )
        }
    }
}

tasks.named("check") { dependsOn("checkProtoSync") }
