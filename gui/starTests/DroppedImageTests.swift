import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// S6 of `plans/GUI_CLIENT_PARITY_PLAN.md`: a single image dropped on the start screen is a frame, not a video.
final class DroppedImageTests: XCTestCase {
    func testTheExtensionsOfAnImageSequence() {
        for name in ["a.jpg", "a.jpeg", "a.tif", "a.tiff", "a.png"] {
            XCTAssertTrue(InitialView.isImageFile("/x/\(name)"), name)
        }
    }

    func testCaseDoesNotMatter() {
        for name in ["IMG_0001.JPG", "IMG_0001.Jpeg", "scan.TIF", "scan.TIFF", "shot.PNG"] {
            XCTAssertTrue(InitialView.isImageFile("/x/\(name)"), name)
        }
    }

    func testAVideoIsNotAnImage() {
        for name in ["clip.mov", "clip.MP4", "clip", "jpg", ".jpg.mov"] {
            XCTAssertFalse(InitialView.isImageFile("/x/\(name)"), name)
        }
    }

    func testTheSharedDropVector() throws {
        let vec = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("gherkin/ui/vectors/dropResolution.json")
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: vec)) as? [String: Any])
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 11)
        for c in cases {
            let name = try XCTUnwrap(c["name"] as? String)
            let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dropvec-\(UUID().uuidString)")
              .resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            for r in try XCTUnwrap(c["create"] as? [String]) {
                let u = root.appendingPathComponent(r)
                if r.hasSuffix("/") {
                    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                } else {
                    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: u.path, contents: Data())
                }
            }
            // As a drop builds them: percent-encoded file URLs.
            let urls = try XCTUnwrap(c["drop"] as? [String]).map { r -> URL in
                let abs = root.appendingPathComponent(r)
                return URL(string: URL(fileURLWithPath: abs.path).absoluteString)!
            }
            let rootPath = root.path
            let rel = { (raw: String) -> String in
                // A folder URL's path may carry a trailing slash; the vector's paths do not.
                var p = raw
                while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
                return p == rootPath ? "" : String(p.dropFirst(rootPath.count + 1))
            }
            var kind = "none"
            var path: String? = nil
            switch InitialView.resolveDrop(urls) {
            case .open(let k, let p): kind = k.rawValue; path = rel(p)
            case .missing(let p): kind = "missing"; path = rel(p)
            case nil: break
            }
            let exp = try XCTUnwrap(c["expected"] as? [String: Any])
            XCTAssertEqual(exp["kind"] as? String, kind, name)
            XCTAssertEqual(exp["path"] as? String, path, name)
        }
    }
}
