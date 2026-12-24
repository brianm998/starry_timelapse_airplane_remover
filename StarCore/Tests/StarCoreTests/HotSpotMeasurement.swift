import XCTest
@testable import StarCore

/// Times the pixel-replacement loops of `FrameAirplaneRemover` and `OutlierGroups.groups(nearby:within:)` against a frame's classification
/// (docs/decisions/3569).  Opt-in, and only meaningful in a release build over a real run:
///
///     star --keep-temp-files -c selective --no-use-gpu -o <out> <a few consecutive frames>
///     STAR_MEASURE_HOTSPOTS=<that run's temp dir> STAR_USE_GPU_FOR_MERGE=0 \
///       swift test -c release -Xswiftc -enable-testing --package-path StarCore --filter HotSpotMeasurement
///
/// `STAR_MEASURE_FRAME` picks the frame (default: the middle one, which has both neighbours).  Nothing is written into the run.
final class HotSpotMeasurement: XCTestCase {

    private static let repetitions = 5

    /// Minimum of `repetitions`, in milliseconds.
    private func best(_ body: () async throws -> Void) async rethrows -> Double {
        var best = Double.infinity
        for _ in 0..<Self.repetitions {
            let start = DispatchTime.now().uptimeNanoseconds
            try await body()
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        return best
    }

    func testHotSpots() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let tempDir = environment["STAR_MEASURE_HOTSPOTS"], !tempDir.isEmpty else {
            throw XCTSkip("set STAR_MEASURE_HOTSPOTS to a run's temp dir to run this")
        }
        var config = try Config.read(fromJsonFilename: "\(tempDir)/config.json")
        config.useGPUForMerge = false
        config.writeOutlierGroupFiles = false

        let sequence = try ImageSequence(dirname: "\(config.imageSequencePath)/\(config.imageSequenceDirname)",
                                         supportedImageFileTypes: [".tif", ".tiff"])
        let filenames = await sequence.filenames
        let info = try await sequence.getImageInfo()
        config.set(imageInfo: info)
        let index = environment["STAR_MEASURE_FRAME"].flatMap(Int.init) ?? filenames.count / 2

        let fixed = config
        let manager = await MainActor.run { ConfigManager(configFilename: "\(tempDir)/config.json", config: fixed) }
        var names: [Int: String] = [:]
        for (i, name) in filenames.enumerated() { names[i] = removePath(fromString: name) }
        let accessor = ImageAccessor(config: fixed, imageSequence: sequence, frameIndexToBaseNameMap: names)

        var frames: [FrameAirplaneRemover] = []
        for i in (index - 1)...(index + 1) {
            frames.append(try await FrameAirplaneRemover(
              with: manager, initialConfig: fixed,
              width: info.imageWidth, height: info.imageHeight, componentsPerPixel: info.componentsPerPixel,
              callbacks: Callbacks(), imageSequence: sequence, atIndex: i,
              outputFilename: "\(fixed.outputPath)/\(fixed.basename)", baseName: removePath(fromString: filenames[i]),
              writeOutputFiles: false, imageAccessor: accessor))
        }
        await frames[0].setNextFrame(frames[1])
        await frames[1].setPreviousFrame(frames[0])
        await frames[1].setNextFrame(frames[2])
        await frames[2].setPreviousFrame(frames[1])
        for frame in frames { try await frame.loadOutliers(loadOnly: true) }

        let frame = frames[1]
        let loaded = await frame.outlierProcessor.getOutlierGroups()
        let groups = try XCTUnwrap(loaded, "the run saved no outliers for frame \(index)")
        let members = await groups.getMembers()
        let groupPixels = members.values.reduce(0) { $0 + $1.pixelSet.count }

        // classification: the generated forests live in StarDecisionTrees, which StarCore cannot import, so this stands in for
        // them by computing every feature of the `.all` set, which is where classification spends its time
        await currentClassifier.set(for: .all) { AllFeaturesClassifier() }
        var decisions: [UInt16: RemoveReason] = [:]
        for (id, group) in members { decisions[id] = await group.shouldRemove() }
        await frame.applyDecisionTreeToAllOutliers()   // warm: images and neighbours' id images, as a run has them
        let classify = await best {
            await frame.clearOutlierGroupValueCaches(includingTrash: false)
            await frame.applyDecisionTreeToAllOutliers()
        }

        for (id, group) in members { if let reason = decisions[id] { _ = await group.shouldRemove(reason) } }

        // the nearby search alone, over the same groups
        _ = await groups.outlierImageDataFunc()
        var found = 0
        let search = await best {
            found = 0
            for group in members.values { found += await groups.groups(nearby: group, within: 80).count }
        }

        var scanned = 0
        let scan = await best {
            scanned = 0
            for group in members.values { scanned += await groups.nearbyByScan(group, within: 80).count }
        }
        XCTAssertEqual(found, scanned)

        // the pixel loops, over the decisions just made
        let original = try await accessor.loadFinal(frameIndex: index, type: .original, atSize: .original)
        let image = try XCTUnwrap(original).ensure16Bits
        guard case .sixteenBit(let pixels) = image.imageData else { return XCTFail("not 16 bit") }
        var removing = 0, keeping = 0
        for group in members.values {
            guard let reason = await group.shouldRemove() else { continue }
            if reason.willRemove { removing += group.pixelSet.count } else { keeping += group.pixelSet.count }
        }
        var buffer = ImageBuffer<UInt16>(pointer: pixels, width: image.width, height: image.height,
                                         components: image.componentsPerPixel)
        let copy = await best {
            _ = ImageBuffer<UInt16>(pointer: pixels, width: image.width, height: image.height,
                                    components: image.componentsPerPixel)
        }
        let removeMask = try await best { _ = try await frame.computeRemovalMask(selecting: .remove) }
        let keepMask = try await best { _ = try await frame.computeRemovalMask(selecting: .keep) }
        // any other image of the right size stands in for the aligned one: the loops' cost is the same
        let remove = try await best {
            try await frame.removeAirplanes(image: image, toData: &buffer, starAlignedImage: image,
                                            earthAlignedImage: nil, horizonMask: nil)
        }
        let replace = try await best {
            try await frame.replaceAirplanes(image: image, toData: &buffer, originalImage: image)
        }

        print(String(format: """
          HOT SPOT MEASUREMENT frame %d (%@) %dx%dx%d, K=%d
            groups %d, group pixels %d (remove %d, keep %d), nearby found %d
            classification %.0f ms, nearby search %.1f ms = %.2f%% of it
            the same search by scanning every pixel %.1f ms
            image buffer copy %.1f ms
            remove mask %.1f ms, removeAirplanes (mask and blend) %.1f ms
            keep mask %.1f ms, replaceAirplanes (mask and blend) %.1f ms
          """, index, names[index] ?? "?", image.width, image.height, image.componentsPerPixel, Self.repetitions,
          members.count, groupPixels, removing, keeping, found,
          classify, search, search / classify * 100, scan, copy, removeMask, remove, keepMask, replace))
    }
}

/// Computes every `.all` feature of a group and decides nothing: the run's own decisions are put back afterwards.
private struct AllFeaturesClassifier: OutlierGroupClassifier {
    func classification(of group: ClassifiableOutlierGroup) async -> Double {
        for feature in OutlierGroupFeature.allCases where feature.isUsed(for: .all) {
            _ = await group.decisionTreeValueAsync(for: feature)
        }
        return 0
    }

    func classification(of features: [OutlierGroupFeature], and values: [Double]) async -> Double { 0 }
}
