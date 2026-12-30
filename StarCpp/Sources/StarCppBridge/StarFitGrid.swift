import Foundation
import StarCpp

/// Matched and available stars of the sky fit on a 6x4 grid over the frame, for one frame
/// pair or summed over many.  A lens the homography cannot model shows as corners whose
/// stars drop out of the fit while the centre's do not.
public struct StarFitGrid: Sendable, Equatable {
    public static let columns = Int(STAR_FIT_COLUMNS)
    public static let rows = Int(STAR_FIT_ROWS)

    /// Fewer stars than this in a region (ground, mostly) and it is not judged.
    public static let minimumStars = 20

    /// Row-major, `columns * rows` of each.
    public private(set) var matched: [Int]
    public private(set) var available: [Int]
    public private(set) var pairCount: Int

    public init() {
        matched = Array(repeating: 0, count: Self.columns * Self.rows)
        available = matched
        pairCount = 0
    }

    public init(matched: [Int], available: [Int], pairCount: Int = 1) {
        precondition(matched.count == Self.columns * Self.rows && available.count == matched.count)
        self.matched = matched
        self.available = available
        self.pairCount = pairCount
    }

    /// One pair's counts from the aligner; nil when the stars made no fit of it.
    init?(_ data: AlignmentWarpInfoData) {
        func counts<T>(_ tuple: T) -> [Int] {
            withUnsafeBytes(of: tuple) { $0.bindMemory(to: Int32.self).map { Int($0) } }
        }
        let available = counts(data.starAvailable)
        guard available.contains(where: { $0 > 0 }) else { return nil }
        self.init(matched: counts(data.starMatched), available: available)
    }

    public static func += (lhs: inout StarFitGrid, rhs: StarFitGrid) {
        for i in lhs.matched.indices {
            lhs.matched[i] += rhs.matched[i]
            lhs.available[i] += rhs.available[i]
        }
        lhs.pairCount += rhs.pairCount
    }

    /// The table, one line per row of the grid after a heading.
    public func tableLines() -> [String] {
        var lines = ["sky star fit over \(pairCount) frame pairs, matched/available by region:"]
        for row in 0..<Self.rows {
            let cells = (0..<Self.columns).map { column in
                let i = row * Self.columns + column
                return "\(matched[i])/\(available[i])"
            }
            lines.append("  " + cells.joined(separator: "  "))
        }
        return lines
    }

    private func percent(_ rate: Double) -> String { "\(Int((rate * 100).rounded()))%" }

    /// One line naming the corner regions that match under half the centre's rate.  Nil when
    /// no pair was measured.
    public func summaryLine() -> String? {
        guard pairCount > 0 else { return nil }
        let start = "sky star fit across \(pairCount) frame pairs: "

        let middleColumns = [Self.columns / 2 - 1, Self.columns / 2]
        let middleRows = [Self.rows / 2 - 1, Self.rows / 2]
        let centre = middleRows.flatMap { row in middleColumns.map { row * Self.columns + $0 } }
        let centreAvailable = centre.reduce(0) { $0 + available[$1] }
        guard centreAvailable >= Self.minimumStars else {
            return start + "too few stars at the centre to judge the corners"
        }
        let centreRate = Double(centre.reduce(0) { $0 + matched[$1] }) / Double(centreAvailable)

        let corners = [("top left", 0),
                       ("top right", Self.columns - 1),
                       ("bottom left", (Self.rows - 1) * Self.columns),
                       ("bottom right", Self.rows * Self.columns - 1)]
        var poor: [String] = []
        var unjudged: [String] = []
        for (name, i) in corners {
            guard available[i] >= Self.minimumStars else {
                unjudged.append(name)
                continue
            }
            let rate = Double(matched[i]) / Double(available[i])
            if rate < centreRate / 2 {
                poor.append("\(name) \(percent(rate)) (\(matched[i])/\(available[i]))")
            }
        }

        var line = start + "the centre matched \(percent(centreRate)) of its stars; "
        line += poor.isEmpty
          ? "no corner region judged is under half that"
          : "corner regions under half that: " + poor.joined(separator: ", ")
        if !unjudged.isEmpty {
            line += "; not judged (fewer than \(Self.minimumStars) stars): " +
              unjudged.joined(separator: ", ")
        }
        return line
    }
}
