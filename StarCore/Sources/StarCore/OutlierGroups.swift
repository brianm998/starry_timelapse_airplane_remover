/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif
import logging
import StarCppBridge

// holds all the outlier groups for a frame
// including the trash

public actor OutlierGroups {

    public let config: Config
    
    public let frameIndex: Int
    // outliers which have been selected through the first round as looking acceptable
    public var members: [UInt16: OutlierGroup] { // keyed by id
        didSet { centerCells = nil }
    }

    // outliers which have failed the first round, but are here if that was wrong
    public var trash: [UInt16: OutlierGroup] // keyed by id

    public func add(_ member: OutlierGroup) {
        // a group is in exactly one of members and trash, same as add([_])
        let moved = isHeld(member)
        members[member.id] = member
        trash.removeValue(forKey: member.id)
        if !moved { releaseOutlierImageData() }
    }

    public func add(_ newMembers: [OutlierGroup]) {
        var changed = false
        for member in newMembers {
            if !isHeld(member) { changed = true }
            self.members[member.id] = member
            self.trash.removeValue(forKey: member.id)
        }
        if changed { releaseOutlierImageData() }
    }

    /// Whether this same instance is already what is held under its id, so that putting it in
    /// members or trash only moves it, and the id image still holds.
    private func isHeld(_ group: OutlierGroup) -> Bool {
        let member = members[group.id]
        let trashed = trash[group.id]
        guard member != nil || trashed != nil else { return false }
        return (member.map { $0 === group } ?? true) && (trashed.map { $0 === group } ?? true)
    }

    public var maxID: UInt16 {
        var ret: UInt16 = 0
        for (id, _) in members {
            if id > ret { ret = id }
        }
        return ret
    }
    
    // adds blobs as outlier groups within the bounds, and slices out
    // any pixels from existing outlier groups within the bounds
    public func add(blobs: [Int32:Blob], within bounds: BoundingBox) async {
        Log.i("frame \(frameIndex) adding \(blobs.count) blobs within bounds \(bounds)")
        for (id, _) in blobs.enumerated() {
            Log.i("frame \(frameIndex) adding blob id \(id)")
        }
        var maxID: UInt16 = 0

        var newMembers: [UInt16: OutlierGroup] = [:]
        var newTrash: [UInt16: OutlierGroup] = [:]

        // iterate through all existing outlier groups, 
        //  if they're inside the bounding box, discard them
        //  if they're overlapping the bounding box, remove offending pixels, keeping the decision
        //  if they're outside the bounding box, keep them
        for (id, _) in members {
            if id > maxID { maxID = id }
        }
        Log.d("frame \(frameIndex) have maxID \(maxID)")
        for (id, group) in members {
            if let overlap = group.bounds.overlap(with: bounds) {
                if bounds.contains(group.bounds) {
                    // this outlier group is entirely within the bounds, dump it
                    Log.i("dumping group of size \(group.size) becasue it is entirely within bounds")
                } else {
                    Log.i("splitting group of size \(group.size) becasue it overlaps with bounds")
                    let blob = await group.blob()
                    await blob.removePixels(within: overlap)
                    let remainder = await blob.outlierGroup(at: frameIndex, withId: id,
                                                            imageWidth: Double(config.imageWidth),
                                                            imageHeight: Double(config.imageHeight))
                    if let reason = await group.shouldRemove() { _ = await remainder.shouldRemove(reason) }
                    newMembers[id] = remainder
                }
            } else {
                // this outlier doesn't overlap at all, keep it
                newMembers[id] = group
            }
        }

        for (id, group) in trash {
            if id > maxID { maxID = id }

            if let overlap = group.bounds.overlap(with: bounds) {
                if bounds.contains(group.bounds) {
                    // this outlier group is entirely within the bounds, dump it
                } else {
                    let blob = await group.blob()
                    await blob.removePixels(within: overlap)
                    let remainder = await blob.outlierGroup(at: frameIndex, withId: id,
                                                            imageWidth: Double(config.imageWidth),
                                                            imageHeight: Double(config.imageHeight))
                    if let reason = await group.shouldRemove() { _ = await remainder.shouldRemove(reason) }
                    newTrash[id] = remainder
                }
            } else {
                // this outlier doesn't overlap at all, keep it
                newTrash[id] = group
            }
        }

        // add the new blobs as outlier groups, largest first, into ids that are free.
        var sized: [(size: Int, key: Int32, blob: Blob)] = []
        for (key, blob) in blobs { sized.append((await blob.size(), key, blob)) }
        sized.sort { $0.size != $1.size ? $0.size > $1.size : $0.key < $1.key }

        var freeIds = FreeOutlierIds(after: maxID)
        var dropped = 0
        for (position, entry) in sized.enumerated() {
            guard let id = freeIds.next(isTaken: { newMembers[$0] != nil || newTrash[$0] != nil }) else {
                dropped = sized.count - position
                break
            }
            newMembers[id] = await entry.blob.outlierGroup(at: frameIndex, withId: id,
                                                           imageWidth: Double(config.imageWidth),
                                                           imageHeight: Double(config.imageHeight))
        }
        if dropped > 0 {
            Log.w("frame \(frameIndex) has no free outlier group id for \(dropped) of \(blobs.count) new blobs, dropping them")
            await StarWarnings.shared.post(.tooManyBlobs(frameIndex: frameIndex,
                                                        found: newMembers.count + newTrash.count + dropped,
                                                        kept: newMembers.count + newTrash.count))
        }

        self.members = newMembers
        self.trash = newTrash
        // after the awaits above, so a query that ran during them leaves no old image behind
        releaseOutlierImageData()
        Log.i("frame \(frameIndex) after adding \(blobs.count) blobs we have \(members.count) blobs")
    }
    
    public func get(with id: UInt16) -> OutlierGroup? { members[id] }
    
    public func dumpInTrash(_ member: OutlierGroup) {
        let moved = isHeld(member)
        trash[member.id] = member
        if !moved { releaseOutlierImageData() }
    }

    public func dumpInTrash(_ newMembers: [OutlierGroup]) {
        var changed = false
        for member in newMembers {
            if !isHeld(member) { changed = true }
            self.trash[member.id] = member
            self.members.removeValue(forKey: member.id)
        }
        if changed { releaseOutlierImageData() }
    }

    /// Set while a group taken out of the trash is not yet in that state on disk.
    public private(set) var hasUnwrittenPromotions = false

    public func promoteFromTrash(_ member: OutlierGroup) {
        hasUnwrittenPromotions = true
        let moved = isHeld(member)
        members[member.id] = member
        trash.removeValue(forKey: member.id)
        if !moved { releaseOutlierImageData() }
    }

    public func asyncHash(into hasher: inout Hasher) async {
        for (_, member) in members {
            hasher.combine(member)
        }
        for (_, member) in trash {
            hasher.combine(member)
        }
    }

    public func getMembers() -> [UInt16: OutlierGroup] { members }

    public func getTrash() -> [UInt16: OutlierGroup] { trash }

    // image data from an image with non zero pixels set with an outlier id
    public var outlierImageData: [UInt16] = [] { // outlier ids for frame, row major indexed
        didSet { idExtents = nil }
    }

    /// Where each id is in `outlierImageData` (a box holding all of its pixels there), from the
    /// pass that built the image.  Nil for an image supplied from outside.
    private var idExtents: [UInt16: IdExtent]?

    /// Member ids by the grid cell their bounds are centred in, built on first use.
    private var centerCells: [GridCell: [UInt16]]?

    private static let cellSize = 128.0

    private struct GridCell: Hashable {
        let x: Int
        let y: Int
    }

    private struct IdExtent {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min

        mutating func include(x: Int, y: Int) {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }

    public func outlierImageDataFunc() -> [UInt16] { // XXX rename this
        if outlierImageData.count == 0 {
            calculateOutlierImageData()
        }
        return outlierImageData
    }

    /// Drop the cached outlier-id image.
    ///
    /// Every change to which groups are held drops it (docs/decisions/3747). Moving a held group
    /// between `members` and `trash` does not, so where a member and a trashed group share pixels
    /// the image keeps the winner it was built with.
    ///
    /// This is a cache, not state: `outlierImageDataFunc()` rebuilds it from `members`
    /// and `trash`, which are untouched here, so dropping it loses nothing. Callers that
    /// already hold the array keep their own copy — Swift arrays are values, so this
    /// cannot pull the ground out from under a reader mid-use.
    ///
    /// Worth dropping because at 42MP it is `imageWidth * imageHeight * 2` = ~80MB per
    /// frame, retained for the life of the frame, and the MemoryMonitor never hears
    /// about it.
    public func releaseOutlierImageData() {
        guard !outlierImageData.isEmpty else { return }
        outlierImageData = []
    }
    
    public func set(outlierImageData: [UInt16]) {
        self.outlierImageData = outlierImageData
    }

    /// Where [pixel] is in the outlier id image, nil if it is outside the image.
    private func imageIndex(of pixel: SortablePixel) -> Int? {
        guard pixel.x >= 0, pixel.x < config.imageWidth, pixel.y >= 0, pixel.y < config.imageHeight else { return nil }
        let index = pixel.y*config.imageWidth+pixel.x
        return index < outlierImageData.count ? index : nil
    }

    public func calculateOutlierImageData() {
        var image = [UInt16](repeating: 0, count: config.imageWidth*config.imageHeight)
        var extents: [UInt16: IdExtent] = [:]
        // members first: a trashed group wins the pixels it shares with one
        for groups in [members, trash] {
            for (id, group) in groups {
                var extent = extents[id] ?? IdExtent()
                for pixel in group.pixelSet {
                    guard pixel.x >= 0, pixel.x < config.imageWidth,
                          pixel.y >= 0, pixel.y < config.imageHeight else { continue }
                    image[pixel.y*config.imageWidth+pixel.x] = id
                    extent.include(x: pixel.x, y: pixel.y)
                }
                extents[id] = extent
            }
        }
        self.outlierImageData = image
        self.idExtents = extents   // after the image: setting it clears these
    }
    
    public init(
      frameIndex: Int,
      members: [UInt16: OutlierGroup] = [:],
      trash: [UInt16: OutlierGroup] = [:],
      config: Config
    ) {
        self.config = config
        self.frameIndex = frameIndex
        self.members = members
        self.trash = trash
        self.outlierImageData = []
    }

    public static func loadOutlierGroupPaintData(from filename: String) async throws -> [UInt16:RemoveReason]? {
        try decodeOutlierGroupPaintData(from: filename)
    }

    static func decodeOutlierGroupPaintData(from filename: String) throws -> [UInt16:RemoveReason]? {
        if FileManager.default.fileExists(atPath: filename) {

            let decoder = JSONDecoder()
            decoder.nonConformingFloatDecodingStrategy = .convertFromString(
              positiveInfinity: "inf",
              negativeInfinity: "-inf",
              nan: "nan")

            // look for OutlierGroupPaintData.json

            // a local file: read it directly, URLSession fails these loads on Linux (NSURLErrorUnsupportedURL)
            let paintData = try Data(contentsOf: URL(fileURLWithPath: filename, isDirectory: false))

            return try decoder.decode([UInt16:RemoveReason].self, from: paintData)
        }
        return nil
    }

    public static let outlierGroupPaintJsonFilename = "OutlierGroupPaintData.json"

    public func clear() {
        self.members = [:]
        self.trash = [:]
        releaseOutlierImageData()
    }

    // uses the newer binary blob format
    public init(
      at frameIndex: Int,
      fromOutlierDir outlierDir: String,
      config: Config
    ) async throws {
        self.frameIndex = frameIndex
        self.config = config
        let blobBinaryLoader = BlobBinaryLoader()
        let blobs = try await blobBinaryLoader.load(from: outlierDir, with: frameIndex)
        Log.i("frame \(frameIndex) loaded \(blobs.count) blobs")
        // no trash file is no trash; one that cannot be read would be written over by the next save
        let trashPath = "\(outlierDir)/\(BlobBinarySaver.trashBinaryFilename)"
        let trashBlobs = FileManager.default.fileExists(atPath: trashPath)
          ? try await blobBinaryLoader.loadTrash(from: outlierDir, with: frameIndex)
          : nil
        let outlierGroupPaintDataFilename = "\(outlierDir)/\(OutlierGroups.outlierGroupPaintJsonFilename)"
        let outlierGroupPaintData: [UInt16:RemoveReason]?
        do {
            outlierGroupPaintData = try await OutlierGroups.loadOutlierGroupPaintData(from: outlierGroupPaintDataFilename)
        } catch {
            Log.w("frame \(frameIndex) cannot read \(outlierGroupPaintDataFilename): \(error)")
            throw OutlierFileUnreadable(path: outlierGroupPaintDataFilename)
        }
        self.members = [:]
        self.trash = [:]
        
        // outliers saved for an image of another size may lie outside this one
        var outsideImage = 0

        for (_, blob) in blobs {
            guard await OutlierGroups.fits(blob, width: config.imageWidth, height: config.imageHeight) else { outsideImage += 1; continue }
            let outlierGroup = await blob.outlierGroup(at: frameIndex,
                                                       imageWidth: Double(config.imageWidth),
                                                       imageHeight: Double(config.imageHeight))
            if let outlierGroupPaintData,
               let shouldRemove = outlierGroupPaintData[outlierGroup.id]
            {
                _ = await outlierGroup.shouldRemove(shouldRemove)
            }
            self.members[outlierGroup.id] = outlierGroup
        }

        if let trashBlobs {
            for (_, blob) in trashBlobs {
                guard await OutlierGroups.fits(blob, width: config.imageWidth, height: config.imageHeight) else { outsideImage += 1; continue }
                let outlierGroup = await blob.outlierGroup(at: frameIndex,
                                                       imageWidth: Double(config.imageWidth),
                                                       imageHeight: Double(config.imageHeight))
                self.trash[outlierGroup.id] = outlierGroup
            }
        }

        if outsideImage > 0 {
            Log.w("frame \(frameIndex) dropped \(outsideImage) outliers outside the \(config.imageWidth)x\(config.imageHeight) image")
        }
    }

    /// Whether every pixel of a loaded blob is inside the image. With the image size unknown there is nothing to check against.
    private static func fits(_ blob: Blob, width: Int, height: Int) async -> Bool {
        guard width > 0, height > 0 else { return true }
        return await blob.getPixels().allSatisfy { $0.x >= 0 && $0.x < width && $0.y >= 0 && $0.y < height }
    }

    // returns outlier groups from this frame that overlap with the given group from another frame
    public func groups(overlapping group: OutlierGroup) async -> [OutlierGroup] {
        if outlierImageData.count == 0 { calculateOutlierImageData() }
        
        var ret: [UInt16: OutlierGroup] = [:]

        for pixel in group.pixelSet {
            guard let index = imageIndex(of: pixel) else { continue }
            let outlierId = outlierImageData[index]
            if outlierId != 0 {
                ret[outlierId] = members[outlierId]
            }
        }

        return Array(ret.values)
    }

    /// The members centred closer than `searchDistance` to `group`'s centre that have a pixel in
    /// the id image within `searchDistance` of its bounds.
    ///
    /// Only members near enough by centre are looked for, and only where each one is in the id
    /// image (docs/decisions/3569); `nearbyByScan` is the plain definition it must agree with.
    public func groups(nearby group: OutlierGroup,
                       within searchDistance: Double) -> [OutlierGroup]
    {
        if outlierImageData.count == 0 { calculateOutlierImageData() }
        guard let idExtents else { return nearbyByScan(group, within: searchDistance) }
        guard searchDistance > 0,
              let window = searchWindow(of: group, within: searchDistance) else { return [] }

        let width = config.imageWidth
        var ret: [OutlierGroup] = []
        outlierImageData.withUnsafeBufferPointer { image in
            for id in membersCentred(near: group.bounds, within: searchDistance) {
                guard id != 0,
                      id != group.id,
                      let outlier = members[id],
                      group.bounds.centerDistance(to: outlier.bounds) < searchDistance,
                      let extent = idExtents[id] else { continue }
                let minX = max(window.min.x, extent.minX), maxX = min(window.max.x, extent.maxX)
                let minY = max(window.min.y, extent.minY), maxY = min(window.max.y, extent.maxY)
                guard minX <= maxX, minY <= maxY else { continue }
                search: for y in minY...maxY {
                    for x in minX...maxX where image[y*width+x] == id {
                        ret.append(outlier)
                        break search
                    }
                }
            }
        }
        return ret
    }

    /// `group`'s bounds grown by `searchDistance` and clipped to the image, nil if nothing is left.
    private func searchWindow(of group: OutlierGroup, within searchDistance: Double) -> BoundingBox? {
        let distance = Int(searchDistance)
        let minX = max(0, group.bounds.min.x - distance)
        let minY = max(0, group.bounds.min.y - distance)
        let maxX = min(config.imageWidth - 1, group.bounds.max.x + distance)
        let maxY = min(config.imageHeight - 1, group.bounds.max.y + distance)
        guard minX <= maxX, minY <= maxY else { return nil }
        return BoundingBox(min: Coord(x: minX, y: minY), max: Coord(x: maxX, y: maxY))
    }

    /// The ids of a superset of the members centred within `distance` of `bounds`' centre.
    private func membersCentred(near bounds: BoundingBox, within distance: Double) -> [UInt16] {
        let centre = bounds.centerDouble
        func cell(_ value: Double) -> Double { (value / Self.cellSize).rounded(.down) }
        let minX = cell(centre.x - distance), maxX = cell(centre.x + distance)
        let minY = cell(centre.y - distance), maxY = cell(centre.y + distance)
        // a search wider than the grid is worth is just every member
        guard (maxX - minX + 1) * (maxY - minY + 1) <= Double(members.count) else { return Array(members.keys) }

        let cells: [GridCell: [UInt16]]
        if let centerCells {
            cells = centerCells
        } else {
            var built: [GridCell: [UInt16]] = [:]
            for (id, member) in members {
                let at = member.bounds.centerDouble
                built[GridCell(x: Int(cell(at.x)), y: Int(cell(at.y))), default: []].append(id)
            }
            centerCells = built
            cells = built
        }

        var ret: [UInt16] = []
        for y in Int(minY)...Int(maxY) {
            for x in Int(minX)...Int(maxX) {
                if let ids = cells[GridCell(x: x, y: y)] { ret += ids }
            }
        }
        return ret
    }

    /// `groups(nearby:within:)` the slow way, over every pixel of the search window: the reference
    /// for the tests, and the answer for an id image whose ids have no known extents.
    func nearbyByScan(_ group: OutlierGroup,
                      within searchDistance: Double) -> [OutlierGroup]
    {
        if outlierImageData.count == 0 { calculateOutlierImageData() }

        var ret: [UInt16: OutlierGroup] = [:]

        if let window = searchWindow(of: group, within: searchDistance) {
            for y in window.min.y...window.max.y {
                for x in window.min.x...window.max.x {
                    let index = y * config.imageWidth + x
                    guard index < outlierImageData.count else { continue }
                    let outlierId = outlierImageData[index]
                    if outlierId != 0,
                       outlierId != group.id,
                       !ret.keys.contains(outlierId),
                       let outlier = members[outlierId],
                       group.bounds.centerDistance(to: outlier.bounds) < searchDistance
                    {
                        ret[outlierId] = outlier
                    }
                }
            }
        }

        return Array(ret.values)
    }

    /// Cut the pixels inside [boundingBox] out of every group crossing it, into new groups.
    ///
    /// Both the remainder and the new piece keep the cut group's decision. The pixels cut
    /// from several groups make one new piece per decision, so one when they agree.
    /// A group with no pixels left is dropped. Remainders and pieces of trash are members.
    public func applyRazor(in boundingBox: BoundingBox, includingTrash: Bool) async -> Bool {
        // ids are picked against members and trash, whatever the razor applies to
        let takenIds = Set(members.keys).union(trash.keys)
        var freeIds = FreeOutlierIds(after: takenIds.max() ?? 0)
        var pieces: [PieceDecision: (id: UInt16, reason: RemoveReason?, pixels: Set<SortablePixel>)] = [:]
        var cutIds: [UInt16] = []
        var remainders: [OutlierGroup] = []

        var candidates = members.sorted { $0.key < $1.key }
        if includingTrash { candidates += trash.sorted { $0.key < $1.key } }

        for (key, group) in candidates {
            guard let overlap = boundingBox.overlap(with: group.bounds) else { continue }
            let blob = await group.blob()
            let cut = await blob.slice(with: overlap)
            if cut.isEmpty { continue }
            let emptied = await blob.size() == 0
            let reason = await group.shouldRemove()
            let decision = PieceDecision(reason)

            if pieces[decision] == nil {
                // with every id in use, a group cut away whole can still pass its own on
                guard let id = freeIds.next(isTaken: { takenIds.contains($0) }) ?? (emptied ? key : nil) else {
                    Log.w("frame \(frameIndex) has no free outlier group id, not cutting group \(key)")
                    continue
                }
                pieces[decision] = (id, reason, [])
            }
            pieces[decision]?.pixels.formUnion(cut)
            cutIds.append(key)

            if !emptied {
                let remainder = await blob.outlierGroup(at: frameIndex,
                                                        imageWidth: Double(config.imageWidth),
                                                        imageHeight: Double(config.imageHeight))
                if let reason { _ = await remainder.shouldRemove(reason) }
                remainders.append(remainder)
            }
        }

        var newGroups = remainders
        for piece in pieces.values {
            let sliced = await Blob(piece.pixels, id: Int32(piece.id), frameIndex: frameIndex)
              .outlierGroup(at: frameIndex,
                            imageWidth: Double(config.imageWidth),
                            imageHeight: Double(config.imageHeight))
            if let reason = piece.reason { _ = await sliced.shouldRemove(reason) }
            newGroups.append(sliced)
        }

        for id in cutIds {
            members.removeValue(forKey: id)
            trash.removeValue(forKey: id)
        }
        for group in newGroups { members[group.id] = group }
        // no await since the groups changed
        if !cutIds.isEmpty { releaseOutlierImageData() }

        return !cutIds.isEmpty
    }

    public func promoteDust(in gestureBounds: BoundingBox) -> [OutlierGroup] {
        var ret: [OutlierGroup] = []
        // only moves held groups, so the id image is kept
        for (key, group) in trash {
            if gestureBounds.contains(group.bounds) {
                trash.removeValue(forKey: key)
                ret.append(group)
                members[key] = group
            }
        }
        return ret
    }
    
    public func deleteOutliers(in gestureBounds: BoundingBox) {
        var removed = false
        for (key, group) in members {
            if gestureBounds.contains(group.bounds) {
                members.removeValue(forKey: key)
                removed = true
            }
        }
        if removed { releaseOutlierImageData() }
    }

    // hopefully faster version to just write out what we need
    public func writeOutliersBinary(to dirname: String) async throws {
        Log.d("frame \(frameIndex) writing \(self.members.count) outliers to file")
        mkdir(dirname)

        // cleared before the writes, which suspend: a promotion made while they run stays flagged
        let hadUnwrittenPromotions = hasUnwrittenPromotions
        hasUnwrittenPromotions = false
        do {
            try await writeBothBinaries(to: dirname)
        } catch {
            if hadUnwrittenPromotions { hasUnwrittenPromotions = true }
            throw error
        }
    }

    /// Rewrite the binaries only if a group was taken out of the trash since they were last written.
    public func writePromotions(to dirname: String) async throws {
        if hasUnwrittenPromotions { try await writeOutliersBinary(to: dirname) }
    }

    /// Members first: a failure between the two leaves a promoted group in both files, never in neither.
    private func writeBothBinaries(to dirname: String) async throws {
        // save members
        try await self.writeBinary(
          outlierMap: self.members,
          to: "\(dirname)/\(BlobBinarySaver.outlierBinaryFilename)"
        )

        // save trash
        try await self.writeBinary(
          outlierMap: self.trash,
          to: "\(dirname)/\(BlobBinarySaver.trashBinaryFilename)"
        )
    }

    // removes outliers.bin and dust.bin from outliers dir for this frame
    /// Remove a frame's stored outlier groups, and its trash, from disk.
    ///
    /// `static` because deleting them cannot be allowed to depend on having loaded them.
    /// This was an instance method, reached through `outlierGroups?` — so a frame whose
    /// outliers had never been read deleted nothing at all and kept its file, which the
    /// next run then loaded and reused.  Nothing in here ever touched `self`.
    public static func removeOutliersBinary(from dirname: String) throws {

        let outlierBinaryFilename = "\(dirname)/\(BlobBinarySaver.outlierBinaryFilename)"
        if FileManager.default.fileExists(atPath: outlierBinaryFilename) {
            try FileManager.default.removeItem(atPath: outlierBinaryFilename)
        }

        let trashFilename = "\(dirname)/\(BlobBinarySaver.trashBinaryFilename)"
        if FileManager.default.fileExists(atPath: trashFilename) {
            try FileManager.default.removeItem(atPath: trashFilename)
        }
    }

    private func writeBinary(outlierMap: [UInt16: OutlierGroup], to filename: String) async throws {
        Log.i("frame \(frameIndex) writing \(outlierMap.count) outliers to file");
        var blobMap: [Int32: Blob] = [:]

        for outlier in outlierMap.values {
            let blob = await outlier.blob()
            if blobMap[blob.id] != nil {
                Log.e("frame \(frameIndex) found duplicate blobId \(blob.id)")
            }
            blobMap[blob.id] = blob
        }
        Log.i("frame \(frameIndex) writing \(blobMap.count) outliers to file");

        try await BlobBinarySaver(blobMap: blobMap).save(to: filename)
    }
    
    // only writes the paint reasons now, outlier image is written elsewhere
    public func write(to dir: String) async throws {
        let frameDir = "\(dir)/\(frameIndex)"
        let outlierGroupPaintDataFilename = "\(frameDir)/OutlierGroupPaintData.json"
        Log.d("frame \(frameIndex) writing outlier group paint data to \(outlierGroupPaintDataFilename)")
        
        mkdir(frameDir)

        // data to save for paint reasons for all outliers in this frame
        var outlierGroupPaintData: [UInt16:RemoveReason] = [:]

        Log.d("frame \(frameIndex) has \(members.count) members")
        
        for group in members.values {
            // collate paint reasons for each group
            if let shouldRemove = await group.shouldRemove() {
                //Log.d("frame \(frameIndex) group \(group.id) shouldRemove \(shouldRemove)")
                outlierGroupPaintData[group.id] = shouldRemove
            }
        }

        // write outlier paint reason json here 
        

        let encoder = JSONEncoder()
//            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
          positiveInfinity: "inf",
          negativeInfinity: "-inf",
          nan: "nan")

        let contents = try encoder.encode(outlierGroupPaintData)
        try contents.write(to: URL(fileURLWithPath: outlierGroupPaintDataFilename), options: .atomic)
        
        Log.d("frame \(frameIndex) wrote outlier group paint data to \(outlierGroupPaintDataFilename): \(contents)")

        // the small count summary beside it, so a client can show badges without loading groups
        try await writeCounts(frameDir: frameDir)
    }

    /// Write `OutlierCounts.json` alone, for a frame whose decisions may not be saved.
    func writeCounts(frameDir: String) async throws {
        let counts = await currentCounts()
        let countsData = try JSONEncoder().encode(counts)
        try countsData.write(to: URL(fileURLWithPath: OutlierCounts.path(frameDir: frameDir)),
                             options: .atomic)
    }

    /// Decision counts of the groups held now, by the rule `FrameAirplaneRemover.updateCombineSubjects` uses.
    public func currentCounts() async -> OutlierCounts {
        var counts = OutlierCounts(positive: 0, negative: 0, undecided: 0, trash: trash.count)
        for group in members.values {
            if let shouldRemove = await group.shouldRemove() {
                if shouldRemove.willRemove { counts.positive += 1 } else { counts.negative += 1 }
            } else {
                counts.undecided += 1
            }
        }
        return counts
    }

    // outputs an 8 bit monochrome image that contains a white
    // value for every pixel that was determined to be an outlier
    public func validationImage() async -> PixelatedImage? {
        await self.validationImageData().image
    }
    
    // outputs image data for an 8 bit monochrome image that contains a white
    // value for every pixel that was determined to be an outlier
    public func validationImageData() async -> ImageBuffer<UInt8> {
        // create base image data array
        var baseData = ImageBuffer<UInt8>(
          width: Int(config.imageWidth),
          height: Int(config.imageHeight)
        )

        // write into this array from the pixels in this group
        for (_, group) in self.members {
            if let shouldRemove = await group.shouldRemove(),
               shouldRemove.willRemove
            {
                /*
                 // paint the group bounds for help debugging
                 
                 for x in group.bounds.min.x...group.bounds.max.x {
                 baseData[group.bounds.min.y*config.imageWidth+x] = 0x8F
                 baseData[group.bounds.max.y*config.imageWidth+x] = 0x8F
                 }

                 for y in group.bounds.min.y...group.bounds.max.y {
                 baseData[y*config.imageWidth+group.bounds.min.x] = 0x8F
                 baseData[y*config.imageWidth+group.bounds.max.x] = 0x8F
                 }
                 */
                //Log.d("group \(group.id) has bounds \(group.bounds)")

                for x in 0 ..< group.bounds.width {
                    for y in 0 ..< group.bounds.height {
                        if group.pixels[y*group.bounds.width+x] != 0 {
                            let imageXBase = x + group.bounds.min.x
                            let imageYBase = y + group.bounds.min.y

                            // add this padding for older data which appears
                            // to have one pixel gaps for some unknown reason 
                            let padding = 1
                            
                            for imageX in imageXBase - padding ... imageXBase + padding {
                                if imageX < 0 { continue }
                                if imageX >= Int(config.imageWidth) { continue }
                                for imageY in imageYBase - padding ... imageYBase + padding {
                                    if imageY < 0 { continue }
                                    if imageY >= Int(config.imageHeight) { continue }
                                    baseData[imageY*Int(config.imageWidth)+imageX] = 0xFF
                                }
                            }
                        }
                    }
                }
            }
        }
        return baseData
    }
}




/// Hands out unused outlier group ids. Ids are UInt16 and shared by members and trash: it
/// starts after the highest in use, then wraps round to 1, never past `BlobIdLimit.maxGroups`.
struct FreeOutlierIds {
    private var candidate: Int
    private var idsTried = 0

    init(after highest: UInt16) { candidate = Int(highest) + 1 }

    /// The next id that is not [isTaken], nil once every id has been tried.
    mutating func next(isTaken: (UInt16) -> Bool) -> UInt16? {
        while idsTried < BlobIdLimit.maxGroups {
            if candidate > BlobIdLimit.maxGroups { candidate = 1 }
            let trial = UInt16(candidate)
            candidate += 1
            idsTried += 1
            if !isTaken(trial) { return trial }
        }
        return nil
    }
}

/// What a razored piece was decided as; classifier scores on the same side are alike.
private struct PieceDecision: Hashable {
    let byUser: Bool?
    let willRemove: Bool

    init(_ reason: RemoveReason?) {
        switch reason {
        case .userSelected?: byUser = true
        case .fromClassifier?: byUser = false
        case nil: byUser = nil
        }
        willRemove = reason?.willRemove ?? false
    }
}

/// How many of a frame's outlier groups are decided each way. Written beside
/// `OutlierGroupPaintData.json` on every save, so the filmstrip badges and fast advance can read
/// a frame's counts without loading its groups (which hold pixel sets).
public struct OutlierCounts: Codable, Equatable, Sendable {
    public var positive: Int
    public var negative: Int
    public var undecided: Int
    public var trash: Int

    public init(positive: Int, negative: Int, undecided: Int, trash: Int) {
        self.positive = positive
        self.negative = negative
        self.undecided = undecided
        self.trash = trash
    }

    public static let filename = "OutlierCounts.json"

    public static func path(frameDir: String) -> String { "\(frameDir)/\(filename)" }

    /// The stored summary, or nil if there is none (a sequence made before it existed) or it is unreadable.
    public static func load(frameDir: String) -> OutlierCounts? {
        guard let data = FileManager.default.contents(atPath: path(frameDir: frameDir)) else { return nil }
        return try? JSONDecoder().decode(OutlierCounts.self, from: data)
    }
}
