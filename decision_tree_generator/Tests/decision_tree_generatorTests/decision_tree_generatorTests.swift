import XCTest
@testable import decision_tree_generator

final class decision_tree_generatorTests: XCTestCase {

    func testDecisionTreeResultsSortByScore() {
        let results = [
            DecisionTreeResult(score: 0.9, message: "high"),
            DecisionTreeResult(score: 0.1, message: "low"),
            DecisionTreeResult(score: 0.5, message: "mid"),
        ]
        XCTAssertEqual(results.sorted().map(\.message), ["low", "mid", "high"])
    }

    func testTreeTestResultsKeepsCounts() {
        let results = TreeTestResults(numberGood: ["a": 3], numberBad: ["a": 1])
        XCTAssertEqual(results.numberGood["a"], 3)
        XCTAssertEqual(results.numberBad["a"], 1)
        XCTAssertTrue(TreeTestResults().numberGood.isEmpty)
    }

    func testLeafNodesClassifyFullyPositiveAndNegative() {
        XCTAssertEqual(FullyPositiveTreeNode(indent: 1).classification(of: [], and: []), 1)
        XCTAssertEqual(FullyNegativeTreeNode(indent: 1).classification(of: [], and: []), -1)
    }

    func testLeafNodeSwiftCodeIndentation() {
        // indent 1: initialIndent + 1 levels of four spaces
        let (code, subtrees) = FullyPositiveTreeNode(indent: 1).swiftCode
        XCTAssertEqual(code, String(repeating: "    ", count: initialIndent + 1) + "return 1")
        XCTAssertTrue(subtrees.isEmpty)

        // a multiple of globalMaxIfDepth wraps to the deepest level
        let (negCode, _) = FullyNegativeTreeNode(indent: globalMaxIfDepth).swiftCode
        XCTAssertEqual(negCode,
                       String(repeating: "    ", count: initialIndent + globalMaxIfDepth) + "return -1")
    }
}
