import StarCore
import StardLib
// A pre-compiled static library, linked by Package.swift.
import StarDecisionTrees

await StardProgram.run {
    // The same classifiers as the cli.
    await registerOutlierClassifiers(
      legacyAll: { OutlierGroupForestClassifier_2436760d() },
      legacyIsolated: { OutlierGroupForestClassifier_f9f52500() })
}
