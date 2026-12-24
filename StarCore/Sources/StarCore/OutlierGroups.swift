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

// holds all the outlier groups for a frame
// including the trash

public actor OutlierGroups {

    public let config: Config
    
    public let frameIndex: Int
    // outliers which have been selected through the first round as looking acceptable
    public var members: [UInt16: OutlierGroup] // keyed by id

    // outliers which have failed the first round, but are here if that was wrong
    public var trash: [UInt16: OutlierGroup] // keyed by id

    public func add(_ member: OutlierGroup) {
        // a group is in exactly one of members and trash, same as add([_])
        members[member.id] = member
        trash.removeValue(forKey: member.id)
    }

    public func add(_ newMembers: [OutlierGroup]) {
        for member in newMembers {
            self.members[member.id] = member
            self.trash.removeValue(forKey: member.id)
        }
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
        //  if they're overlapping the bounding box, remove offending pixels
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
                    newMembers[id] = await blob.outlierGroup(at: frameIndex, withId: id,
                                                          imageWidth: Double(config.imageWidth),
                                                          imageHeight: Double(config.imageHeight))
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
                    newTrash[id] = await blob.outlierGroup(at: frameIndex, withId: id,
                                                          imageWidth: Double(config.imageWidth),
                                                          imageHeight: Double(config.imageHeight))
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
        Log.i("frame \(frameIndex) after adding \(blobs.count) blobs we have \(members.count) blobs")
    }
    
    public func get(with id: UInt16) -> OutlierGroup? { members[id] }
    
    public func dumpInTrash(_ member: OutlierGroup) {
        trash[member.id] = member
    }

    public func dumpInTrash(_ newMembers: [OutlierGroup]) {
        for member in newMembers {
            self.trash[member.id] = member
            self.members.removeValue(forKey: member.id)
        }
    }

    public func promoteFromTrash(_ member: OutlierGroup) {
        members[member.id] = member
        trash.removeValue(forKey: member.id)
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
    public var outlierImageData: [UInt16] = [] // outlier ids for frame, row major indexed

    public func outlierImageDataFunc() -> [UInt16] { // XXX rename this
        if outlierImageData.count == 0 {
            calculateOutlierImageData()
        }
        return outlierImageData
    }

    /// Drop the cached outlier-id image.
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
        self.outlierImageData = [UInt16](repeating: 0, count: config.imageWidth*config.imageHeight)
        for (id, group) in members {
            for pixel in group.pixelSet {
                if let index = imageIndex(of: pixel) {
                    outlierImageData[index] = id
                }
            }
        }
        for (id, group) in trash {
            for pixel in group.pixelSet {
                if let index = imageIndex(of: pixel) {
                    outlierImageData[index] = id
                }
            }
        }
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
        let trashBlobs = try? await blobBinaryLoader.loadTrash(from: outlierDir, with: frameIndex)
        let outlierGroupPaintDataFilename = "\(outlierDir)/\(OutlierGroups.outlierGroupPaintJsonFilename)"
        let outlierGroupPaintData = try await OutlierGroups.loadOutlierGroupPaintData(from: outlierGroupPaintDataFilename)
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

    public func groups(nearby group: OutlierGroup,
                       within searchDistance: Double) -> [OutlierGroup]
    {
        if outlierImageData.count == 0 { calculateOutlierImageData() }

        var ret: [UInt16: OutlierGroup] = [:]

        let intSearchDistance = Int(searchDistance)
        
        var minX = group.bounds.min.x - intSearchDistance
        var minY = group.bounds.min.y - intSearchDistance
        var maxX = group.bounds.max.x + intSearchDistance
        var maxY = group.bounds.max.y + intSearchDistance

        if minX < 0 { minX = 0 }
        if minY < 0 { minY = 0 }
        if maxX >= config.imageWidth { maxX = config.imageWidth - 1 }
        if maxY >= config.imageHeight { maxY = config.imageHeight - 1 }

        if minX <= maxX, minY <= maxY {
            for y in minY...maxY {
                for x in minX...maxX {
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

        return !cutIds.isEmpty
    }

    public func promoteDust(in gestureBounds: BoundingBox) -> [OutlierGroup] {
        var ret: [OutlierGroup] = []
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
        for (key, group) in members {
            if gestureBounds.contains(group.bounds) {
                members.removeValue(forKey: key)
            }
        }
    }

    // hopefully faster version to just write out what we need
    public func writeOutliersBinary(to dirname: String) async throws {
        Log.d("frame \(frameIndex) writing \(self.members.count) outliers to file")
        mkdir(dirname)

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
