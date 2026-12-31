
import Foundation

// describes an object able to classify an OutlierGroup
// (or just its feature vector) to a value of -1 (not paintable)
// to a value of 1 (paintable).  0 is unknown, any other value
// gives the possibility of the result, with +1 and -1 being 100% sure.
public protocol OutlierGroupClassifier: Sendable {

    // returns -1 for negative, +1 for positive
    func classification(of group: ClassifiableOutlierGroup) async -> Double

    // returns -1 for negative, +1 for positive
    func classification (
      of features: [OutlierGroupFeature],        // parallel
      and values: [Double]                        // arrays
    ) async -> Double
}


extension OutlierGroupClassifier {
    /// Whether this classifier reads sky persistence (only a table model that was fitted with it).
    var wantsSkyPersistence: Bool {
        (self as? TableForestClassifier)?.usesSkyPersistence ?? false
    }
}
