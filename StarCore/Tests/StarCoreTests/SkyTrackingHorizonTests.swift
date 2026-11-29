import XCTest
import StarCppBridge
@testable import StarCore

final class SkyTrackingHorizonTests: XCTestCase {

    // MARK: - synthetic scenes

    /// A scene as 8-bit BGR rows. `sky(y)` and `ground(y)` give (b, g, r); `ridge(x)` is the first ground row.
    /// Stars are single bright pixels scattered in the sky.
    private func scene(width w: Int, height h: Int,
                       ridge: (Int) -> Int,
                       sky: (Int) -> (Double, Double, Double),
                       ground: (Int) -> (Double, Double, Double),
                       stars: Bool = true) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h * 3)
        var state: UInt64 = 987654321
        func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
        for y in 0..<h {
            for x in 0..<w {
                let c = y < ridge(x) ? sky(y) : ground(y)
                let o = (y * w + x) * 3
                px[o] = UInt8(max(0, min(255, c.0.rounded())))
                px[o + 1] = UInt8(max(0, min(255, c.1.rounded())))
                px[o + 2] = UInt8(max(0, min(255, c.2.rounded())))
            }
        }
        if stars {
            for _ in 0..<(w * h / 400) {
                let x = Int(next() % UInt64(w)), y = Int(next() % UInt64(h))
                if y < ridge(x) - 3 { for k in 0..<3 { px[(y * w + x) * 3 + k] = 255 } }
            }
        }
        return px
    }

    private func wrap8(_ px: [UInt8], width w: Int, height h: Int, channels: Int) -> MatWrapper {
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: px.count)
        for i in 0..<px.count { data[i] = px[i] }
        let mat = MatWrapper(width: w, height: h,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: Int32(channels)),
                             bytesPerRow: w * channels, data: UnsafeMutableRawPointer(data), takeOwnership: true)
        data.deallocate()
        return mat
    }

    private func wrap16(_ px: [UInt8], width w: Int, height h: Int, channels: Int) -> MatWrapper {
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: px.count)
        for i in 0..<px.count { data[i] = UInt16(px[i]) * 257 }
        let mat = MatWrapper(width: w, height: h,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: Int32(channels)),
                             bytesPerRow: w * channels * 2, data: UnsafeMutableRawPointer(data), takeOwnership: true)
        data.deallocate()
        return mat
    }

    private func jaggedRidge(_ x: Int) -> Int { 200 + Int(12 * sin(Double(x) / 50)) + (x / 7) % 3 }

    // Bright blue fading to pale; ground has the same luminance (±3) but is shifted in chroma by ΔLab ≈ 8.
    private func blueSky(_ y: Int) -> (Double, Double, Double) {
        let t = Double(y) / 400
        return (235 - 5 * t, 170 + 40 * t, 100 + 100 * t)
    }
    private func paleGround(_ y: Int) -> (Double, Double, Double) {
        let s = blueSky(y)
        return (s.0 + 16, s.1, s.2 - 6)
    }

    // MARK: - A1

    func testFindsLowContrastRidge() {
        let w = 800, h = 400
        let px = scene(width: w, height: h, ridge: jaggedRidge, sky: blueSky, ground: paleGround)
        let img = wrap8(px, width: w, height: h, channels: 3)
        let top = [Int32](repeating: 150, count: w), bot = [Int32](repeating: 300, count: w)
        let got = PixelatedImageBridge.skyTrackingHorizon(img, bandTopY: top, bandBottomY: bot)
        var good = 0
        for x in 0..<w where abs(Int(got[x]) - jaggedRidge(x)) <= 2 { good += 1 }
        XCTAssertGreaterThanOrEqual(Double(good) / Double(w), 0.98, "\(good)/\(w) columns within 2 px")
    }

    // MARK: - A2

    func testIgnoresStrongerEdgeBelowTheRidge() {
        let w = 800, h = 400
        let ground: (Int) -> (Double, Double, Double) = { y in
            let g = self.paleGround(y)
            // a darker, strongly contrasting layer starting well below the ridge
            return y >= 262 ? (g.0 - 120, g.1 - 120, g.2 - 120) : g
        }
        let px = scene(width: w, height: h, ridge: { _ in 200 }, sky: blueSky, ground: ground)
        let img = wrap8(px, width: w, height: h, channels: 3)
        let top = [Int32](repeating: 150, count: w), bot = [Int32](repeating: 330, count: w)
        let got = PixelatedImageBridge.skyTrackingHorizon(img, bandTopY: top, bandBottomY: bot)
        let good = got.filter { abs(Int($0) - 200) <= 2 }.count
        XCTAssertGreaterThanOrEqual(Double(good) / Double(w), 0.98)
    }

    // MARK: - A3

    func testOnlyBandedColumnsAreSolved() {
        let w = 4000, h = 300
        let px = scene(width: w, height: h, ridge: { _ in 150 }, sky: blueSky, ground: paleGround, stars: false)
        let img = wrap8(px, width: w, height: h, channels: 3)
        var top = [Int32](repeating: -1, count: w), bot = [Int32](repeating: -1, count: w)
        for x in 1000..<1060 { top[x] = 100; bot[x] = 250 }
        top[1030] = -1                                   // a hole inside the span
        let got = PixelatedImageBridge.skyTrackingHorizon(img, bandTopY: top, bandBottomY: bot)
        XCTAssertEqual(got.count, w)
        for x in 0..<w {
            if x >= 1000 && x < 1060 && x != 1030 {
                XCTAssertGreaterThanOrEqual(got[x], 0, "column \(x)")
            } else {
                XCTAssertEqual(got[x], -1, "column \(x)")
            }
        }
    }

    // MARK: - A4

    func testDepthsAndChannelsAgree() {
        let w = 600, h = 400
        let grey: (Int) -> (Double, Double, Double) = { y in let v = 200 - 30 * Double(y) / 400; return (v, v, v) }
        let greyGround: (Int) -> (Double, Double, Double) = { y in let v = grey(y).0 - 14; return (v, v, v) }
        let px3 = scene(width: w, height: h, ridge: jaggedRidge, sky: grey, ground: greyGround)
        var px1 = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { px1[i] = px3[i * 3] }
        let top = [Int32](repeating: 150, count: w), bot = [Int32](repeating: 300, count: w)
        let a = PixelatedImageBridge.skyTrackingHorizon(wrap8(px3, width: w, height: h, channels: 3), bandTopY: top, bandBottomY: bot)
        let b = PixelatedImageBridge.skyTrackingHorizon(wrap16(px3, width: w, height: h, channels: 3), bandTopY: top, bandBottomY: bot)
        let c = PixelatedImageBridge.skyTrackingHorizon(wrap8(px1, width: w, height: h, channels: 1), bandTopY: top, bandBottomY: bot)
        for x in 0..<w {
            XCTAssertLessThanOrEqual(abs(a[x] - b[x]), 1, "16-bit, column \(x)")
            XCTAssertLessThanOrEqual(abs(a[x] - c[x]), 1, "gray, column \(x)")
        }
        let near = a.enumerated().filter { abs(Int($0.element) - jaggedRidge($0.offset)) <= 2 }.count
        XCTAssertGreaterThan(Double(near) / Double(w), 0.9, "the scene itself is solved")
    }

    // MARK: - A5

    func testDemoFrame() throws {
        let frame = "/sp/tmp/DEMO_PREP/09_24_2022-a7riii-2_ProRes-444_Rec.709F_OriRes_30_UHQ/image_0001.jpg"
        let ref = "/sp/tmp/DEMO_PREP/star_temp_09_24_2022-a7riii-2_ProRes-444_Rec.709F_OriRes_30_UHQ/horizonReference/image_0001.tif"
        let fm = FileManager.default
        guard fm.fileExists(atPath: frame), fm.fileExists(atPath: ref) else {
            throw XCTSkip("demo frame or reference not present")
        }
        let image = try XCTUnwrap(PixelatedImage(filename: frame))
        let mask = try XCTUnwrap(PixelatedImage(filename: ref)?.asHorizonMask)
        let line = CombinedHorizonDetector.extractHorizonY(from: mask)
        let w = image.mat.cols, h = image.mat.rows
        XCTAssertEqual(line.count, w)
        // 1200-px moving average of the defined reference values
        var prefix = [Double](repeating: 0, count: w + 1), cnt = [Int](repeating: 0, count: w + 1)
        for x in 0..<w {
            prefix[x + 1] = prefix[x] + (line[x].map(Double.init) ?? 0)
            cnt[x + 1] = cnt[x] + (line[x] == nil ? 0 : 1)
        }
        var top = [Int32](repeating: -1, count: w), bot = [Int32](repeating: -1, count: w)
        for x in 0..<w {
            let lo = max(0, x - 600), hi = min(w, x + 600)
            guard cnt[hi] - cnt[lo] > 0 else { continue }
            let avg = Int((prefix[hi] - prefix[lo]) / Double(cnt[hi] - cnt[lo]))
            top[x] = Int32(max(0, avg - 250)); bot[x] = Int32(min(h - 1, avg + 250))
        }
        let got = PixelatedImageBridge.skyTrackingHorizon(image.mat, bandTopY: top, bandBottomY: bot)
        var sum = 0.0, n = 0
        for x in 0..<w { if let r = line[x], got[x] >= 0 { sum += abs(Double(got[x]) - Double(r)); n += 1 } }
        XCTAssertGreaterThan(n, w / 2)
        XCTAssertLessThanOrEqual(sum / Double(n), 4.0, "mean error")
    }

    // MARK: - spike filter / search below the band

    func testRemovesNarrowSpike() {
        let w = 800, h = 400
        let ridge: (Int) -> Int = { x in (400..<411).contains(x) ? 80 : 200 }
        let px = scene(width: w, height: h, ridge: ridge, sky: blueSky, ground: paleGround)
        let img = wrap8(px, width: w, height: h, channels: 3)
        let top = [Int32](repeating: 20, count: w), bot = [Int32](repeating: 300, count: w)
        let got = PixelatedImageBridge.skyTrackingHorizon(img, bandTopY: top, bandBottomY: bot)
        for x in 390..<422 { XCTAssertLessThanOrEqual(abs(Int(got[x]) - 200), 2, "column \(x): \(got[x])") }
        var off = PixelatedImageBridge.skyTrackingHorizon(img, bandTopY: top, bandBottomY: bot,
            params: { var p = pib_sky_tracking_default_params(); p.spikeMaxWidth = 0; return p }())
        XCTAssertLessThan(off[405], 100, "filter off keeps the spike")
        off.removeAll()
    }

    func testKeepsWidePeak() {
        let w = 800, h = 400
        let ridge: (Int) -> Int = { x in (400..<460).contains(x) ? 50 : 200 }
        let px = scene(width: w, height: h, ridge: ridge, sky: blueSky, ground: paleGround)
        let img = wrap8(px, width: w, height: h, channels: 3)
        let top = [Int32](repeating: 20, count: w), bot = [Int32](repeating: 300, count: w)
        let got = PixelatedImageBridge.skyTrackingHorizon(img, bandTopY: top, bandBottomY: bot)
        for x in 405..<455 { XCTAssertLessThanOrEqual(abs(Int(got[x]) - 50), 2, "column \(x): \(got[x])") }
    }

    func testSearchesBelowTheBand() {
        let w = 800, h = 400
        let px = scene(width: w, height: h, ridge: { _ in 200 }, sky: blueSky, ground: paleGround)
        let img = wrap8(px, width: w, height: h, channels: 3)
        let top = [Int32](repeating: 20, count: w), bot = [Int32](repeating: 120, count: w)
        let r = PixelatedImageBridge.skyTrackingHorizonWithFound(img, bandTopY: top, bandBottomY: bot)
        for x in 0..<w {
            XCTAssertLessThanOrEqual(abs(Int(r.horizonY[x]) - 200), 2, "column \(x)")
            XCTAssertEqual(r.found[x], 1, "column \(x)")
        }
    }

    func testReportsColumnsWithNoEdge() {
        let w = 400, h = 400
        let sky: (Int) -> (Double, Double, Double) = { _ in (200, 150, 100) }
        let px = scene(width: w, height: h, ridge: { _ in h }, sky: sky, ground: sky, stars: false)
        let img = wrap8(px, width: w, height: h, channels: 3)
        let top = [Int32](repeating: 100, count: w), bot = [Int32](repeating: 200, count: w)
        let r = PixelatedImageBridge.skyTrackingHorizonWithFound(img, bandTopY: top, bandBottomY: bot)
        for x in 0..<w {
            XCTAssertEqual(r.found[x], 0, "column \(x)")
            XCTAssertEqual(r.horizonY[x], 200, "column \(x)")
        }
    }

    func testDemoFrameStraightBand() throws {
        let frame = "/sp/tmp/DEMO_PREP/09_24_2022-a7riii-2_ProRes-444_Rec.709F_OriRes_30_UHQ/image_0001.jpg"
        let ref = "/sp/tmp/DEMO_PREP/star_temp_09_24_2022-a7riii-2_ProRes-444_Rec.709F_OriRes_30_UHQ/horizonReference/image_0001.tif"
        let fm = FileManager.default
        guard fm.fileExists(atPath: frame), fm.fileExists(atPath: ref) else {
            throw XCTSkip("demo frame or reference not present")
        }
        let image = try XCTUnwrap(PixelatedImage(filename: frame))
        let mask = try XCTUnwrap(PixelatedImage(filename: ref)?.asHorizonMask)
        let line = CombinedHorizonDetector.extractHorizonY(from: mask)
        let w = image.mat.cols, h = image.mat.rows
        let defined = line.compactMap { $0 }.sorted()
        let median = defined[defined.count / 2]
        let top = [Int32](repeating: Int32(max(0, median - 250)), count: w)
        let bot = [Int32](repeating: Int32(min(h - 1, median + 250)), count: w)
        let got = PixelatedImageBridge.skyTrackingHorizon(image.mat, bandTopY: top, bandBottomY: bot)
        var sum = 0.0, n = 0, worst = 0
        for x in 0..<w { if let r = line[x], got[x] >= 0 {
            let e = abs(Int(got[x]) - r); sum += Double(e); n += 1; worst = max(worst, e) } }
        XCTAssertGreaterThan(n, w / 2)
        XCTAssertLessThanOrEqual(sum / Double(n), 4.0, "mean error")
        XCTAssertLessThanOrEqual(worst, 60, "worst column")
    }
}
