// SPDX-License-Identifier: GPL-3.0-or-later
package com.star.desktop.testimpact

import org.junit.platform.engine.TestExecutionResult
import org.junit.platform.engine.support.descriptor.ClassSource
import org.junit.platform.launcher.TestExecutionListener
import org.junit.platform.launcher.TestIdentifier
import java.io.File

/**
 * For the test impact map (docs/test-impact-map.md), only under `-Pstar.testimpact`: when a top-level test class
 * finishes, writes what JaCoCo's agent has recorded to `<class>.exec`. The build gives every class a JVM of its own,
 * so the file holds that class's coverage, lazy and `object` initialisers included. A failure here is only logged
 * by the launcher; the generator then finds no file and lists the class as incomplete.
 */
class PerClassCoverageListener : TestExecutionListener {
    override fun executionFinished(testIdentifier: TestIdentifier, testExecutionResult: TestExecutionResult) {
        val dir = System.getProperty("star.testimpact.dir") ?: return
        val name = (testIdentifier.source.orElse(null) as? ClassSource)?.className ?: return
        if ('$' in name) return
        // By reflection: the agent's runtime is on the test JVM's classpath only, not the compiler's.
        val agent = Class.forName("org.jacoco.agent.rt.RT").getMethod("getAgent").invoke(null)
        val data = Class.forName("org.jacoco.agent.rt.IAgent")
            .getMethod("getExecutionData", Boolean::class.javaPrimitiveType)
            .invoke(agent, false) as ByteArray
        File(dir).mkdirs()
        File(dir, "$name.exec").writeBytes(data)
    }
}
