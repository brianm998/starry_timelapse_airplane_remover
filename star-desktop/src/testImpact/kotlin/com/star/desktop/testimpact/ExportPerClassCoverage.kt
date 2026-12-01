// SPDX-License-Identifier: GPL-3.0-or-later
package com.star.desktop.testimpact

import org.jacoco.core.analysis.Analyzer
import org.jacoco.core.analysis.CoverageBuilder
import org.jacoco.core.analysis.ICounter
import org.jacoco.core.tools.ExecFileLoader
import java.io.File

/**
 * `testImpactExport`: turns every `<class>.exec` in the first argument into `<class>.lcov` beside it, analysing the
 * class files under the other arguments (without the generated protobuf classes). `SF:` names are
 * `package/path/File.kt`; scripts/ci/test_impact_map.py finds the source file each one means.
 */
fun main(args: Array<String>) {
    require(args.size >= 2) { "usage: <exec dir> <classes dir>..." }
    val execDir = File(args[0])
    val classFiles = args.drop(1).map(::File).flatMap { root ->
        root.walkTopDown()
            .filter { it.isFile && it.extension == "class" }
            .filterNot { it.relativeTo(root).invariantSeparatorsPath.startsWith("com/star/proto/") }
            .toList()
    }.map { it.path to it.readBytes() }
    check(classFiles.isNotEmpty()) { "no class files under ${args.drop(1)}" }
    val execFiles = execDir.listFiles { file -> file.extension == "exec" }.orEmpty()
    for (exec in execFiles.sorted()) {
        val loader = ExecFileLoader()
        loader.load(exec)
        val builder = CoverageBuilder()
        val analyzer = Analyzer(loader.executionDataStore, builder)
        for ((path, bytes) in classFiles) analyzer.analyzeClass(bytes, path)
        File(execDir, "${exec.nameWithoutExtension}.lcov").bufferedWriter().use { out ->
            for (source in builder.sourceFiles) {
                if (source.firstLine < 0) continue
                out.write("SF:${source.packageName}/${source.name}\n")
                for (number in source.firstLine..source.lastLine) {
                    val status = source.getLine(number).status
                    if (status == ICounter.EMPTY) continue
                    out.write("DA:$number,${if (status == ICounter.NOT_COVERED) 0 else 1}\n")
                }
                out.write("end_of_record\n")
            }
        }
    }
    println("testImpactExport: ${execFiles.size} classes")
}
