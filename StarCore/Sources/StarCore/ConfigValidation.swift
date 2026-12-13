import Foundation
import logging

extension Config {
    /// Returns a copy with every value that would trap or misbehave clamped to a usable one,
    /// and one message per change naming the key, the bad value and the value used.
    /// Idempotent: a valid config comes back unchanged with no messages.
    public func validated() -> (Config, [String]) {
        var c = self
        var messages: [String] = []
        let int32Max = Int(Int32.max)

        func note(_ key: String, _ bad: Any, _ used: Any) {
            messages.append("config: \(key) \(bad) is not usable, using \(used)")
        }
        func clampInt(_ key: String, _ path: WritableKeyPath<Config, Int>, _ lo: Int, _ hi: Int) {
            let v = c[keyPath: path]
            let n = min(max(v, lo), hi)
            if n != v { note(key, v, n); c[keyPath: path] = n }
        }
        func minInt(_ key: String, _ path: WritableKeyPath<Config, Int>, _ fallback: Int) {
            let v = c[keyPath: path]
            if v < 1 { note(key, v, fallback); c[keyPath: path] = fallback }
        }

        let defaultSearch = Config().horizonSearchSize
        if c.horizonSearchSize.count < 2 || c.horizonSearchSize[0] < 16 || c.horizonSearchSize[1] < 16 {
            note("horizonSearchSize", c.horizonSearchSize, defaultSearch)
            let tail = c.horizonSearchSize.count > 2 ? Array(c.horizonSearchSize[2...]) : []
            c.horizonSearchSize = defaultSearch + tail
        }

        clampInt("mergeMemoryMultiplier", \.mergeMemoryMultiplier, 0, Int.max)
        clampInt("outlierMemoryMultiplier", \.outlierMemoryMultiplier, 0, Int.max)
        clampInt("horizonMemoryMultiplier", \.horizonMemoryMultiplier, 0, Int.max)

        clampInt("alignmentMaxKeypoints", \.alignmentMaxKeypoints, 0, int32Max)
        clampInt("alignmentGroundHorizonExtension", \.alignmentGroundHorizonExtension, 0, int32Max)
        clampInt("alignmentSkyHorizonExtension", \.alignmentSkyHorizonExtension, 0, int32Max)
        clampInt("alignmentBaseImageDilateSize", \.alignmentBaseImageDilateSize, 0, int32Max)
        clampInt("alignmentBaseImageThresholdValue", \.alignmentBaseImageThresholdValue, 0, int32Max)

        minInt("thumbnailWidth", \.thumbnailWidth, Config.defaultThumbnailWidth)
        minInt("thumbnailHeight", \.thumbnailHeight, Config.defaultThumbnailHeight)
        minInt("previewWidth", \.previewWidth, Config.defaultPreviewWidth)
        minInt("previewHeight", \.previewHeight, Config.defaultPreviewHeight)

        if !(c.pixelThreshold.isFinite && c.pixelThreshold > 0) {
            let d = Config().pixelThreshold
            note("pixelThreshold", c.pixelThreshold, d)
            c.pixelThreshold = d
        }
        return (c, messages)
    }

    /// Validates and logs each distinct message once.
    static func validatedAndLogged(_ config: Config) -> Config {
        let (c, messages) = config.validated()
        for m in messages where LogOnChange.configBlock.changed("ConfigValidation:" + m, m) {
            Log.w(m)
        }
        return c
    }
}
