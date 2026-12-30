import XCTest
import StarCore
@testable import Star

/// Where the two clients used to differ (#4561): the Render Video pickers, the length and size texts, and how the edit view
/// fits and zooms.  The vectors are shared with the desktop's tests.
@MainActor
final class ClientParityBehaviourTests: XCTestCase {

    override func setUp() async throws { StarLocalization.shared.languageOverride = "en" }
    override func tearDown() async throws { StarLocalization.shared.languageOverride = nil }

    private func vectors(_ name: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
          .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("gherkin/ui/vectors/\(name)"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testThePickersGiveTheSharedChoiceInEveryCase() throws {
        let file = try vectors("renderCascade.json")
        let codecs = try XCTUnwrap(file["codecs"] as? [[String: Any]]).map { codec in
            RenderCascade.Codec(
              name: codec["codec"] as! String, defaultMuxers: codec["defaultMuxers"] as! [String],
              encoders: (codec["encoders"] as! [[String: Any]]).map {
                  RenderCascade.Encoder(name: $0["encoder"] as! String, pixelFormats: $0["pixelFormats"] as! [String],
                                        muxers: $0["muxers"] as! [String])
              })
        }
        func choice(_ any: Any?) throws -> RenderChoice {
            let c = try XCTUnwrap(any as? [String: String])
            return RenderChoice(frameRate: .fps_24,
                                codec: try XCTUnwrap(FFmpegCodec(rawValue: c["codec"]!)),
                                encoder: try XCTUnwrap(FFmpegEncoder(rawValue: c["encoder"]!)),
                                pixelFormat: try XCTUnwrap(FFmpegPixelFormat(rawValue: c["pixelFormat"]!)),
                                muxer: try XCTUnwrap(FFmpegMuxer(rawValue: c["muxer"]!)))
        }
        let cases = try XCTUnwrap(file["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            XCTAssertEqual(try choice(c["wanted"]).cascaded(codecChanged: c["codecChanged"] as! Bool, in: codecs),
                           try choice(c["expected"]), c["name"] as! String)
        }
    }

    func testLengthAndSizeTextsAreTheSharedOnes() throws {
        for c in try XCTUnwrap(vectors("durationFormat.json")["cases"] as? [[String: Any]]) {
            let seconds = (c["seconds"] as! NSNumber).doubleValue
            XCTAssertEqual(formatTimeInterval(seconds), c["expected"] as? String, "\(seconds) s")
        }
        for c in try XCTUnwrap(vectors("byteFormat.json")["cases"] as? [[String: Any]]) {
            let bytes = (c["bytes"] as! NSNumber).int64Value
            XCTAssertEqual(sizeText(bytes), c["expected"] as? String, "\(bytes) bytes")
        }
    }

    func testTheFrameFitsByWhicheverOfWidthAndHeightRunsOutFirst() {
        let content = CGSize(width: 4000, height: 2000)
        XCTAssertEqual(FrameZoom.fit(view: CGSize(width: 400, height: 1000), content: content), 0.1, "tall view: the width")
        XCTAssertEqual(FrameZoom.fit(view: CGSize(width: 4000, height: 500), content: content), 0.25, "wide view: the height")
    }

    func testAResizeKeepsTheZoomWithinTheNewLimits() {
        XCTAssertEqual(FrameZoom.resized(0.5, oldFit: 0.25, newFit: 0.25, max: 1), 0.5, "still in range: kept")
        XCTAssertEqual(FrameZoom.resized(0.25, oldFit: 0.25, newFit: 0.125, max: 1), 0.125, "at fit: stays at fit")
        XCTAssertEqual(FrameZoom.resized(0.5, oldFit: 0.25, newFit: 0.2, max: 1), 0.4, accuracy: 1e-9,
                       "twice fit stays twice fit, as on the desktop")
        XCTAssertEqual(FrameZoom.resized(1, oldFit: 0.25, newFit: 0.5, max: 1), 1, "never past the maximum")
    }

    func testADoubleClickSwitchesBetweenFitAndActualSize() {
        XCTAssertEqual(FrameZoom.doubleClicked(0.25, fit: 0.25, max: 2), 1)
        XCTAssertEqual(FrameZoom.doubleClicked(1, fit: 0.25, max: 2), 0.25)
        XCTAssertEqual(FrameZoom.doubleClicked(0.3, fit: 0.25, max: 2), 0.25, "anything closer in than fit goes back")
        XCTAssertEqual(FrameZoom.doubleClicked(0.25, fit: 0.25, max: 0.5), 0.5, "as close to 100% as the limit allows")
    }

    func testCommandAndTheWheelZoomWithinTheLimits() {
        XCTAssertEqual(FrameZoom.wheeled(0.5, notches: 1, fit: 0.25, max: 1), 0.55, accuracy: 1e-9)
        XCTAssertEqual(FrameZoom.wheeled(0.25, notches: -3, fit: 0.25, max: 1), 0.25)
        XCTAssertEqual(FrameZoom.wheeled(0.9, notches: 10, fit: 0.25, max: 1), 1)
    }
}
