import XCTest
import StarCppBridge
@testable import StarCore

/// A moving-camera horizon merge pins its neighbour masks, so overlapping merges decode
/// each mask once.
final class HorizonMergePinTests: FrameHarnessTestCase {

    /// What the store's decoder was asked for, and whether the path was pinned then.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var decodes: [String: [Bool]] = [:]
        func record(_ path: String, pinned: Bool) {
            lock.lock(); decodes[path, default: []].append(pinned); lock.unlock()
        }
        func reset() { lock.lock(); decodes = [:]; lock.unlock() }
        var all: [String: [Bool]] {
            lock.lock(); defer { lock.unlock() }
            return decodes
        }
    }

    private var originalDecoder: (@Sendable (String) -> MatWrapper?)?

    override func tearDown() {
        if let originalDecoder { DecodedFrameStore.shared.decoder = originalDecoder }
        originalDecoder = nil
        super.tearDown()
    }

    private func setUpMovingSequence() async throws -> (FrameHarness, [String]) {
        let h = try await FrameHarness.make(frameCount: 6, named: "horizonpin") { config, _ in
            config.tripodHeadWasMoving = true
            config.useGPUForMerge = false
        }
        harness = h
        var masks: [String] = []
        for index in 0..<6 {
            masks.append(try h.plantImage(FrameHarness.flatMask(width: 128, height: 96, at: 40 + index * 3),
                                          ofType: .horizon, frameIndex: index))
            await h.frames[index].setNumberOfAlignedFrames()
        }
        return (h, masks)
    }

    private func record() async -> Recorder {
        // registers the store as the C++ merge's loader
        _ = await imageCache.prepareUpdate()
        let recorder = Recorder()
        let decoder = DecodedFrameStore.shared.decoder
        originalDecoder = decoder
        DecodedFrameStore.shared.decoder = { path in
            if path.contains("horizonpin") {
                recorder.record(path, pinned: DecodedFrameStore.shared.isPinned(path))
            }
            return decoder(path)
        }
        return recorder
    }

    private func pixels(_ mask: HorizonMask?) throws -> [UInt8] {
        guard case .eightBit(let buffer) = try XCTUnwrap(mask).image.imageData else {
            throw "not an 8 bit mask"
        }
        return Array(buffer)
    }

    func testMergePinsEveryNeighbourMaskAndReleasesAfter() async throws {
        let (h, masks) = try await setUpMovingSequence()
        let neighbours = await h.frames[2].getHorizonMergeIndices()
        XCTAssertFalse(neighbours.isEmpty)
        let recorder = await record()
        let before = DecodedFrameStore.shared.pinnedPathCount

        let merged = try await h.frames[2].createMergedHorizonMask()

        XCTAssertNotNil(merged)
        let decodes = recorder.all
        for index in neighbours {
            XCTAssertEqual(decodes[masks[index]], [true], "mask \(index) was not decoded under a pin")
        }
        XCTAssertEqual(DecodedFrameStore.shared.pinnedPathCount, before)
    }

    func testOverlappingMergesDecodeEachSharedMaskOnce() async throws {
        let (h, masks) = try await setUpMovingSequence()
        let first = await h.frames[2].getHorizonMergeIndices()
        let second = await h.frames[3].getHorizonMergeIndices()
        let shared = Set(first).intersection(second)
        XCTAssertFalse(shared.isEmpty)

        let alone2 = try pixels(await h.frames[2].createMergedHorizonMask())
        let alone3 = try pixels(await h.frames[3].createMergedHorizonMask())

        let recorder = await record()
        // stands in for a concurrent op
        let pin = DecodedFrameStore.shared.pin(masks)
        defer { pin.release() }
        let together2 = try pixels(await h.frames[2].createMergedHorizonMask())
        let together3 = try pixels(await h.frames[3].createMergedHorizonMask())

        let decodes = recorder.all
        for index in shared {
            XCTAssertEqual(decodes[masks[index]]?.count, 1, "mask \(index) was decoded more than once")
        }
        XCTAssertEqual(together2, alone2)
        XCTAssertEqual(together3, alone3)
    }
}
