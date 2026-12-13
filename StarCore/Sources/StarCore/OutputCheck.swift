import Foundation

/// End-of-run checks that the delivered output is all there.
public enum OutputCheck {
    /// One entry per frame in `frameIndices` that has no `.final` image at original size.
    public static func missingFinals(imageAccessor: ImageAccessor,
                                     frameIndices: some Sequence<Int>) -> [String]
    {
        var missing: [String] = []
        for frameIndex in frameIndices {
            if !imageAccessor.imageExists(frameIndex: frameIndex, ofType: .final, atSize: .original) {
                let path = imageAccessor.nameForImage(frameIndex: frameIndex, ofType: .final,
                                                      atSize: .original) ?? "?"
                missing.append(localized("run.error.output_missing", frameIndex, path))
            }
        }
        return missing
    }
}
