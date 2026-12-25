package com.star.desktop

import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The `gradlew` shell script, run from a directory with a space in its name against a fake java. */
class GradleWrapperScriptTest {
    @Test
    fun pathAndArgumentsWithSpacesReachJavaUnsplit() {
        // A POSIX sh script; Windows uses gradlew.bat.
        if (System.getProperty("os.name").startsWith("Windows")) return

        val script = listOf(File("gradlew"), File("star-desktop/gradlew")).first { it.isFile }
        // Real path: the script resolves its home with `pwd -P`, and /var is a link on macOS.
        val home = Files.createTempDirectory("star gradlew ").toRealPath().toFile()
        try {
            val copy = script.copyTo(File(home, "gradlew"))
            val java = File(home, "fake jdk/bin/java")
            java.parentFile.mkdirs()
            java.writeText("#!/bin/sh\nprintf '%s\\n' \"\$@\"\n")
            assertTrue(java.setExecutable(true))

            val output = File(home, "output.txt")
            val builder = ProcessBuilder("/bin/sh", copy.path, "--version", "two words", "-Pkey=a b")
                .redirectErrorStream(true)
                .redirectOutput(output)
            builder.environment().apply {
                put("JAVA_HOME", File(home, "fake jdk").path)
                remove("JAVA_OPTS")
                put("GRADLE_OPTS", "\"-Dstar.probe=x y\"")
            }
            val process = builder.start()
            if (!process.waitFor(60, TimeUnit.SECONDS)) {
                process.destroyForcibly()
                error("gradlew did not finish: ${output.readText()}")
            }
            val args = output.readText().lines().dropLastWhile { it.isEmpty() }
            val all = args.joinToString("\n")

            assertEquals(0, process.exitValue(), all)
            assertTrue("-Dstar.probe=x y" in args, all)
            val classpath = args.indexOf("-classpath")
            assertTrue(classpath >= 0, all)
            assertEquals("${home.path}/gradle/wrapper/gradle-wrapper.jar", args.getOrNull(classpath + 1), all)
            assertTrue("org.gradle.wrapper.GradleWrapperMain" in args, all)
            assertEquals(listOf("--version", "two words", "-Pkey=a b"), args.takeLast(3), all)
        } finally {
            home.deleteRecursively()
        }
    }
}
