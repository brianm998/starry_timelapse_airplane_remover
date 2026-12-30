import XCTest
@testable import StarCore

/// `gherkin/ui/vectors/renderCascade.json`: the Render Video pickers' rule, which the gui and the desktop are held to as well.
final class RenderCascadeTests: XCTestCase {

    private struct Vectors: Decodable {
        struct Encoder: Decodable { let encoder: String; let pixelFormats: [String]; let muxers: [String] }
        struct Codec: Decodable { let codec: String; let defaultMuxers: [String]; let encoders: [Encoder] }
        struct Choice: Decodable { let codec, encoder, pixelFormat, muxer: String }
        struct Case: Decodable { let name: String; let wanted: Choice; let codecChanged: Bool; let expected: Choice }
        let codecs: [Codec]
        let cases: [Case]
    }

    func testEveryCaseOfTheSharedVectors() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let vectors = try JSONDecoder().decode(
          Vectors.self, from: Data(contentsOf: root.appendingPathComponent("gherkin/ui/vectors/renderCascade.json")))
        let codecs = vectors.codecs.map { codec in
            RenderCascade.Codec(name: codec.codec, defaultMuxers: codec.defaultMuxers, encoders: codec.encoders.map {
                RenderCascade.Encoder(name: $0.encoder, pixelFormats: $0.pixelFormats, muxers: $0.muxers)
            })
        }
        XCTAssertFalse(vectors.cases.isEmpty)
        func choice(_ c: Vectors.Choice) -> RenderCascade.Choice {
            RenderCascade.Choice(codec: c.codec, encoder: c.encoder, pixelFormat: c.pixelFormat, muxer: c.muxer)
        }
        for c in vectors.cases {
            XCTAssertEqual(RenderCascade.resolve(choice(c.wanted), codecChanged: c.codecChanged, in: codecs),
                           choice(c.expected), c.name)
        }
    }
}
