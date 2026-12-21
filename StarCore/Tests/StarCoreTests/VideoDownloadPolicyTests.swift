import XCTest
import StarCore

final class VideoDownloadPolicyTests: XCTestCase {
    private typealias Policy = VideoDownloadPolicy

    func testRefusalDescriptionsInsertInputVerbatim() throws {
        let input = "http://example.com/video.mov"
        for refusal in [VideoDownloadRefusal.notALink(input), .notHTTPS(input)] {
            let message = try XCTUnwrap(refusal.errorDescription)
            XCTAssertTrue(message.contains(input))
            XCTAssertFalse(message.contains("$" + input))
        }
    }

    func testSchemes() throws {
        let link = "https://example.com/a/b.mov"
        XCTAssertEqual(try Policy.check(" \(link)\n").get().absoluteString, link)
        for text in ["http://example.com/x.mp4", "ftp://example.com/x"] {
            XCTAssertEqual(Policy.check(text), .failure(.notHTTPS(text)))
        }
        for text in ["file:///x.mov", "not a url", "https:///foo"] {
            XCTAssertEqual(Policy.check(text), .failure(.notALink(text)))
        }
        XCTAssertTrue(Policy.looksLikeURL("HTTP://localhost"))
        XCTAssertTrue(Policy.looksLikeURL("Https://example.com"))
        XCTAssertFalse(Policy.looksLikeURL("/tmp/https://example.com"))
        XCTAssertFalse(Policy.looksLikeURL("clip.mov"))
    }

    func testLoopbackHTTP() throws {
        for host in ["127.0.0.1", "localhost", "[::1]"] {
            let link = "http://\(host):8080/x.mp4"
            XCTAssertEqual(Policy.check(link), .failure(.notHTTPS(link)))
            XCTAssertEqual(try Policy.check(link, allowLoopbackHTTP: true).get().absoluteString, link)
        }
        let remote = "http://localhost.example.org/x"
        XCTAssertEqual(Policy.check(remote, allowLoopbackHTTP: true), .failure(.notHTTPS(remote)))
    }

    func testYouTube() {
        for link in ["https://www.youtube.com/watch?v=x", "https://youtu.be/x",
                     "https://m.youtube.com/x", "https://music.youtube.com/x",
                     "https://www.youtube-nocookie.com/embed/x", "HTTPS://YOUTUBE.COM./x"] {
            XCTAssertEqual(Policy.check(link), .failure(.youTube))
        }
        XCTAssertNoThrow(try Policy.check("https://notyoutube.com/x.mp4").get())
    }

    func testVimeo() throws {
        for host in ["vimeo.com", "player.vimeo.com", "vod.vimeocdn.com"] {
            let url = try Policy.check("https://\(host)/123").get()
            XCTAssertTrue(Policy.isVimeoHost(url.host))
        }
        XCTAssertFalse(Policy.isVimeoHost("notvimeo.com"))
        XCTAssertFalse(Policy.isVimeoHost(nil))
    }

    func testDropbox() throws {
        let link = "https://www.dropbox.com/s/abc/x.mov"
        XCTAssertEqual(try Policy.check(link + "?dl=0").get().absoluteString, link + "?dl=1")
        XCTAssertEqual(try Policy.check(link).get().absoluteString, link + "?dl=1")
        let share = "https://dropbox.com/x?rlkey=abc"
        XCTAssertEqual(try Policy.check(share).get().absoluteString, share + "&dl=1")
        XCTAssertEqual(try Policy.check(share + "&dl=1").get().absoluteString, share + "&dl=1")
    }
}
