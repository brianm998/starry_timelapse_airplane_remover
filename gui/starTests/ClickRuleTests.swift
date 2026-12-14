import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// Layer 0 of the parity plan (§6.2.4), E1 and E2: what a click on an outlier group does is `gherkin/ui/vectors/clickRules.json`, which the
/// desktop's `ClickRules` and `OutlierDecisions` are held to as well (`ClickRulesVectorTest`).
final class ClickRuleTests: XCTestCase {
    private func doc() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("gherkin/ui/vectors/clickRules.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func reason(_ name: String) throws -> RemoveReason? {
        switch name {
        case "undecided": return nil
        case "classifierRemove": return .fromClassifier(1.0)
        case "classifierKeep": return .fromClassifier(-1.0)
        case "userRemove": return .userSelected(true)
        case "userKeep": return .userSelected(false)
        default: throw XCTSkip("unknown decision \(name)")
        }
    }

    func testSelectionLinesNeverTakeAClick() {
        XCTAssertFalse(OutlierGroupView.frameLinesTakeHits, "a line drawn over a group would take the click that belongs to the group")
    }

    func testArrowsAreBehindEveryGroupAndSmallerGroupsOnTop() {
        XCTAssertTrue(OutlierGroupView.arrowsAreBehindGroups)
        XCTAssertGreaterThan(OutlierGroupView.groupZIndex(position: 0), 0, "above the arrows layer")
        XCTAssertGreaterThan(OutlierGroupView.groupZIndex(position: 3), OutlierGroupView.groupZIndex(position: 2), "a later, smaller group on top")
    }

    func testAClickLeavesTheDecisionTheVectorSays() throws {
        let cases = try XCTUnwrap(try doc()["toggle"] as? [[String: String]])
        XCTAssertEqual(cases.count, 7 * 5, "seven tools, five starting decisions")
        for c in cases {
            let after = try XCTUnwrap(try reason(try XCTUnwrap(c["after"])))
            let tool = try XCTUnwrap(ToolType(rawValue: try XCTUnwrap(c["tool"])))
            XCTAssertEqual(OutlierGroupView.decisionAfterClick(try reason(try XCTUnwrap(c["decision"])), tool: tool), after, "\(c)")
        }
    }

    func testAClickOnAGroupDoesWhatTheVectorSays() throws {
        let cases = try XCTUnwrap(try doc()["groupClick"] as? [[String: Any]])
        // `allCases` leaves out `.none`, which the vector has with the others: every tool, the switch on and off, a decided and an undecided group
        XCTAssertEqual(Set(cases.compactMap { $0["tool"] as? String }), Set(ToolType.allCases.map(\.rawValue) + [ToolType.none.rawValue]))
        XCTAssertEqual(cases.count, (ToolType.allCases.count + 1) * 4)
        for c in cases {
            let tool = try XCTUnwrap(ToolType(rawValue: try XCTUnwrap(c["tool"] as? String)))
            let expected: OutlierGroupView.GroupClick = (c["expected"] as? String) == "multiChoiceSheet" ? .openMultiChoice : .applyTool
            XCTAssertEqual(OutlierGroupView.groupClick(tool: tool,
                                                      multiChoice: try XCTUnwrap(c["multiChoice"] as? Bool),
                                                      decided: try XCTUnwrap(c["decided"] as? Bool)),
                           expected, "\(c)")
        }
    }

    /// The probe (`outlier.first`) is a group a click can hit. On the CI VM's default window the frame is 180 pt wide for a 6000 px frame
    /// (0.03 pt a pixel), and the old choice, the smallest group, was 0.9 x 0.3 pt: the element existed and was never hittable.
    func testTheProbeGroupIsOneAClickCanHit() {
        typealias C = OutlierGroupView.ProbeCandidate
        func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> BoundingBox {
            BoundingBox(between: CGPoint(x: x, y: y), and: CGPoint(x: x + w - 1, y: y + h - 1))
        }
        let pointsPerPixel: CGFloat = 0.03
        // ids: big 1, tiny 2, thin 3, few 4, middle 5, cover 6
        let big = C(id: 1, bounds: box(1000, 1000, 400, 300), size: 5000)        // 12 x 9 pt
        let tiny = C(id: 2, bounds: box(3000, 500, 30, 10), size: 200)           // 0.9 x 0.3 pt, the old choice
        let thin = C(id: 3, bounds: box(2000, 2000, 600, 100), size: 900)        // 18 x 3 pt: too thin
        let few = C(id: 4, bounds: box(4000, 4000, 300, 300), size: 40)           // not over 40 pixels

        // drawn biggest first, so the last is on top; the old rule took the last one with more than 40 pixels
        let drawn = [big, thin, tiny, few]
        XCTAssertEqual(drawn.last(where: { $0.size > 40 })?.id, 2, "the old rule picks the sub-point group")
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: drawn, pointsPerPixel: pointsPerPixel), 1)

        // a group drawn later on top of the centre of `big` takes the click: the next smallest is chosen
        let middle = C(id: 5, bounds: box(5000, 1000, 250, 250), size: 3000)   // 7.5 x 7.5 pt
        let cover = C(id: 6, bounds: box(1100, 1050, 200, 200), size: 2000)     // 6 x 6 pt, on `big`'s centre
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [big, middle, cover, tiny], pointsPerPixel: pointsPerPixel), 6,
                       "the smallest group a click can hit is `cover`; `big` is under it")
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [big, cover, middle, tiny], pointsPerPixel: pointsPerPixel), 6)
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [cover, big, middle, tiny], pointsPerPixel: pointsPerPixel), 5,
                       "`big` is drawn over `cover`'s centre, and it is not the smaller one")

        // zoomed in, every group is big enough but `tiny` (10 pt tall) and `few`: the one with the most room is chosen
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: drawn, pointsPerPixel: 1), 3)

        // a 22 x 6 pt box is too thin for a click, whatever is around it
        let slim = C(id: 7, bounds: box(100, 100, 22, 6), size: 100)
        let roomy = C(id: 8, bounds: box(500, 500, 14, 14), size: 150)
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [roomy, slim], pointsPerPixel: 1), 8)
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [slim], pointsPerPixel: 1), 7, "fallback: the smallest group over 40 pixels")

        // a box whose centre an EARLIER-drawn bigger box covers is rejected too
        let under = C(id: 9, bounds: box(0, 0, 20, 20), size: 100)
        let over = C(id: 10, bounds: box(0, 0, 60, 60), size: 3000)
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [over, under, roomy], pointsPerPixel: 1), 8)

        // clearance order: of two clear boxes the one farther from its neighbours wins
        let near = C(id: 11, bounds: box(1000, 1000, 20, 20), size: 100)
        let nearer = C(id: 12, bounds: box(1040, 1000, 20, 20), size: 100)
        let far = C(id: 13, bounds: box(5000, 5000, 30, 30), size: 100)
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [near, nearer, far], pointsPerPixel: 1), 13)

        // a stacked cluster as in the CI log: a thin 22 x 6 pt box buried among overlapping groups, one clear group off to the side
        var cluster: [C] = []
        for i in 0..<14 {
            let id = UInt16(20 + i)
            let x: Int = 460 + i * 2
            let y: Int = 215 + i
            let w: Int = 22 + i % 3
            let h: Int = 20 + i
            cluster.append(C(id: id, bounds: box(x, y, w, h), size: 500))
        }
        let lone = C(id: 40, bounds: box(900, 900, 15, 15), size: 100)
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: cluster + [lone], pointsPerPixel: 1), 40)

        // nothing is big enough: the smallest group over 40 pixels, as before; nothing over 40 pixels: none
        XCTAssertEqual(OutlierGroupView.probeGroupId(groups: [thin, tiny, few], pointsPerPixel: pointsPerPixel), 2)
        XCTAssertNil(OutlierGroupView.probeGroupId(groups: [few], pointsPerPixel: pointsPerPixel))
        XCTAssertNil(OutlierGroupView.probeGroupId(groups: [], pointsPerPixel: pointsPerPixel))
    }
}


/// #1511: a startup picture choice is outlined by hover, or by focus only after a key was pressed.
final class PictureChoiceOutlineTests: XCTestCase {
    func testNothingOutlinedOnFirstAppearance() {
        XCTAssertFalse(PictureChoiceButton.outlineVisible(hovering: false, focused: true, keyboardNavigated: false))
        XCTAssertFalse(PictureChoiceButton.outlineVisible(hovering: false, focused: false, keyboardNavigated: false))
    }

    func testHoverOutlines() {
        XCTAssertTrue(PictureChoiceButton.outlineVisible(hovering: true, focused: false, keyboardNavigated: false))
    }

    func testFocusOutlinesAfterKeyboardNavigation() {
        XCTAssertTrue(PictureChoiceButton.outlineVisible(hovering: false, focused: true, keyboardNavigated: true))
        XCTAssertFalse(PictureChoiceButton.outlineVisible(hovering: false, focused: false, keyboardNavigated: true))
    }
}
