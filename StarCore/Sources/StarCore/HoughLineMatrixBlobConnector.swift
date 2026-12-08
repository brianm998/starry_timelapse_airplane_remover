import Foundation
import StarCppBridge
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

public actor OptionalActor<T> {
    private var internalValue: T? = nil

    public init(_ value: T? = nil) { internalValue = value }
    
    public var value: T? { internalValue }

    public func set(_ value: T?) { internalValue = value }
}

// attempts to combine blobs which are along detected lines by:
// 
// partitioning the full blob map image into a number of smaller slightly overlapping segments
// then iterating over lines in order of score, keeping track of what blobs are detected.
// within some pixel radius of each line, then combines blobs that are 'close enough'
//
// First a list of matching blobs from each segment is determined for each segment parallel
// Then the full list of matching blobs is condensed into groups of matching blobs
// Last these matching blobs are condensed into single blobs
public actor HoughLineMatrixBlobConnector {

    let analyzer: BlobAnalyzer
    let frameIndex: Int
    
    init(blobMap: [Int32: Blob],
         width: Int,
         height: Int,
         frameIndex: Int) async
    {
        self.frameIndex = frameIndex
        self.analyzer = await BlobAnalyzer(blobMap: blobMap,
                                           width: width,
                                           height: height,
                                           frameIndex: frameIndex)
    }

    private var internalBlobMap: [Int32:Blob] = [:]
    
    public func blobMap() async -> [Int32:Blob] { internalBlobMap }

    public struct Args: Sendable, Hashable, Equatable, Argable, Codable, Identifiable {
        let elementWidth: Int  // size in pixels of the width of each matrix element
        let elementHeight: Int // size in pixels of the height of each matrix element
        /// How much each element overlaps its neighbors. The presets (and saved steps) hold a
        /// percentage such as 20; a fraction such as 0.2 means the same. See `overlapFraction`.
        let overlapPercent: Double
        let maxHoughLines: Int     // max number of hough lines to iterate over
        let sideIterationPixels: Int // pixel radius on line iteration
        let maxBlobDistance: Double // max blob distance on line before being connected
        
        public typealias Types = ArgType
        public var id: Self { self }

        /// `overlapPercent` as the fraction `mat_wrapper_split` wants. It computes
        /// `step = tile * (1 - overlap)`, so a percentage such as 20 gave a negative step and no
        /// tiles at all. Values above 1 are percentages; 0...1 are already fractions.
        public var overlapFraction: Double {
            overlapPercent > 1 ? overlapPercent / 100 : overlapPercent
        }

        public func description(for type: ArgType) -> String {
            switch type {
            case .elementWidth:
                return "size in pixels of the width of each matrix element"
            case .elementHeight:
                return "size in pixels of the height of each matrix element"
            case .overlapPercent:
                return "how much each element overlaps its neighbors, as a percentage (20) or a fraction (0.2)"
            case .maxHoughLines:
                return "max number of hough lines to iterate over"
            case .sideIterationPixels:
                return "pixel radius on line iteration"
            case .maxBlobDistance:
                return "max blob distance on line before being connected"
            }
        }
        
        public enum ArgType: CaseIterable, Hashable {
            case elementWidth
            case elementHeight
            case overlapPercent
            case maxHoughLines
            case sideIterationPixels
            case maxBlobDistance
        }
        
        public func isInteger(_ type: ArgType) -> Bool {
            switch type {
            case .overlapPercent:
                return false
            case .maxBlobDistance:
                return false
            default:
                return true
            }
        }
        public func isOptional(_ type: ArgType) -> Bool { false }
        
        public func value(for type: ArgType) -> Double? {
            switch type {
            case .elementWidth:
                return Double(elementWidth)
            case .elementHeight:
                return Double(elementHeight)
            case .overlapPercent:
                return overlapPercent
            case .maxHoughLines:
                return Double(maxHoughLines)
            case .sideIterationPixels:
                return Double(sideIterationPixels)
            case .maxBlobDistance:
                return maxBlobDistance
            }
        }
        
        public func doubleUpdate(for type: ArgType, value: Double) -> Args? {
            switch type {
            case .overlapPercent:
                return Args(elementWidth: self.elementWidth,
                            elementHeight: self.elementHeight,
                            overlapPercent: value,
                            maxHoughLines: self.maxHoughLines,
                            sideIterationPixels: self.sideIterationPixels,
                            maxBlobDistance: self.maxBlobDistance)

            case .maxBlobDistance:
                return Args(elementWidth: self.elementWidth,
                            elementHeight: self.elementHeight,
                            overlapPercent: self.overlapPercent,
                            maxHoughLines: self.maxHoughLines,
                            sideIterationPixels: self.sideIterationPixels,
                            maxBlobDistance: value)
                
            default:
                return nil
            }
        }
        
        public func intUpdate(for type: ArgType, value: Int) -> Args? {
            switch type {
            case .elementWidth:
                return Args(elementWidth: value,
                            elementHeight: self.elementHeight,
                            overlapPercent: self.overlapPercent,
                            maxHoughLines: self.maxHoughLines,
                            sideIterationPixels: self.sideIterationPixels,
                            maxBlobDistance: self.maxBlobDistance)
            case .elementHeight:
                return Args(elementWidth: self.elementWidth,
                            elementHeight: value,
                            overlapPercent: self.overlapPercent,
                            maxHoughLines: self.maxHoughLines,
                            sideIterationPixels: self.sideIterationPixels,
                            maxBlobDistance: self.maxBlobDistance)
            case .overlapPercent:
                return nil
            case .maxHoughLines:
                return Args(elementWidth: self.elementWidth,
                            elementHeight: self.elementHeight,
                            overlapPercent: self.overlapPercent,
                            maxHoughLines: value,
                            sideIterationPixels: self.sideIterationPixels,
                            maxBlobDistance: self.maxBlobDistance)
            case .sideIterationPixels:
                return Args(elementWidth: self.elementWidth,
                            elementHeight: self.elementHeight,
                            overlapPercent: self.overlapPercent,
                            maxHoughLines: self.maxHoughLines,
                            sideIterationPixels: value,
                            maxBlobDistance: self.maxBlobDistance)
            case .maxBlobDistance:
                return nil
            }
        }

        public init(elementWidth: Int,
                    elementHeight: Int,
                    overlapPercent: Double,
                    maxHoughLines: Int,
                    sideIterationPixels: Int,
                    maxBlobDistance: Double)
        {
            self.elementWidth = elementWidth
            self.elementHeight = elementHeight
            self.overlapPercent = overlapPercent
            self.maxHoughLines = maxHoughLines
            self.sideIterationPixels = sideIterationPixels
            self.maxBlobDistance = maxBlobDistance
        }
    }

    /// The tiles `image` is cut into for `args`: elements of at most elementWidth x elementHeight
    /// whose neighbors overlap by `args.overlapFraction`.
    static func tiles(of image: PixelatedImage, args: Args) -> [ImageMatrixElement] {
        image.splitIntoMatrix(maxWidth: args.elementWidth,
                              maxHeight: args.elementHeight,
                              overlapPercent: args.overlapFraction)
    }

    public func process(_ args: Args) async {

        //let startTime = Date().timeIntervalSince1970
        
        // two images of the frame: blob ids (for lookup) and the blob pixels' own
        // brightness (for scoring lines)
        guard let blobIdImage = await analyzer.pixelatedImage,
              let fullFrameImage = await analyzer.brightnessImage()
        else {
            Log.w("unable to create full frame image")
            return
        }

        // Both are split identically, so element i of each covers the same pixels.
        // The line finder scores `matrix` (brightness); `blobMatrix` is only an id lookup.
        let matrix = Self.tiles(of: fullFrameImage, args: args)
        let blobMatrix = Self.tiles(of: blobIdImage, args: args)
        guard matrix.count == blobMatrix.count else {
            Log.w("brightness and blob id tilings differ \(matrix.count) vs \(blobMatrix.count)")
            return
        }

        //let t2 = Date().timeIntervalSince1970

        // start with the full list of blobs from the analyzer
        internalBlobMap = await analyzer.mapOfBlobs()
        Log.d("frame \(frameIndex) starting with \(internalBlobMap.count) blobs")

        let initialBlobCount = internalBlobMap.count
        
        // determine what blobs can be combined
        let mappings = await withTaskGroup(of: Set<BlobMapping>.self) { taskGroup in
            // for each matrix element:
            for (index, element) in matrix.enumerated() {
                let blobElement = blobMatrix[index]
                taskGroup.addTask { [self] in
                    let ret = await StarCore.process(element: element,
                                                     blobElement: blobElement,
                                                     with: args,
                                                     frameIndex: frameIndex,
                                                     blobMap: internalBlobMap)
                    Log.d("frame \(frameIndex) element \(index) is done")
                    return ret
                }
            }
            var ret = Set<BlobMapping>()
            for await blobMapping in taskGroup {
                Log.d("ret \(ret.count) adding \(blobMapping.count) mappings")
                ret = ret.union(blobMapping) // XXX Crashed here :(
                Log.d("ret \(ret.count) after adding \(blobMapping.count) mappings")
            }
            Log.d("returning set")
            return ret
        }
        Log.d("frame \(frameIndex) done calculating lines got \(mappings.count) mappings")

        let blobMapper = BlobMapper(mappings: mappings)
        
        // next produce a list of blob ids that are all part of a new combined blob
        let mappingLists = blobMapper.mappingLists

        Log.d("frame \(frameIndex) combining blobs into \(mappingLists.count) merged blobs")
        await withTaskGroup(of: [Blob].self) { taskGroup in
            for mappingList in mappingLists {
                // a list of blobs that should all be removed
                //Log.d("mappingList.list.count \(mappingList.list.count)")

                let blobList = mappingList.compactMap { internalBlobMap[$0] }

                //Log.d("blobList.count \(blobList.count)")

                // remove blob ids from the list from the blob map
                for blobId in mappingList { internalBlobMap.removeValue(forKey: blobId) }

                taskGroup.addTask { 
                    return await StarCore.combine(blobList)
                }
                for await blobs in taskGroup {
                    // the merged blob, and any blob it refused (see `combine`): none may be lost
                    for blob in blobs { internalBlobMap[blob.id] = blob }
                }
            }
        }
        let finalBlobCount = internalBlobMap.count
        Log.d("frame \(frameIndex) done with \(internalBlobMap.count) blobs \(initialBlobCount-finalBlobCount) difference")
    }
}

/// Merges `blobList` into its first blob and returns that blob followed by every blob it refused.
///
/// `absorb` refuses a blob that would take the total past 65,535 pixels (the saved format's
/// limit). Callers have already taken all of these blobs out of the blob map, so a refused one,
/// which this used to ignore, simply vanished along with its pixels. It comes back here instead
/// and goes back in the map as the blob it was.
internal func combine(_ blobList: [Blob]) async -> [Blob] {
    if blobList.count == 0 { return [] }
    let first = blobList[0]
    var refused: [Blob] = []
    for i in 1..<blobList.count {
        if await !first.absorb(blobList[i]) { refused.append(blobList[i]) }
    }
    return [first] + refused
}

/// Whether any pixel of a blob-id image is non-zero, i.e. whether any blob touches the element.
fileprivate func hasAnyBlobPixel(_ image: PixelatedImage) -> Bool {
    switch image.imageData {
    case .eightBit(let buffer): return buffer.contains { $0 != 0 }
    case .sixteenBit(let buffer): return buffer.contains { $0 != 0 }
    case .thirtyTwoBit(let buffer): return buffer.contains { $0 != 0 }
    }
}

fileprivate func process(element: ImageMatrixElement,
                         blobElement: ImageMatrixElement,
                         with args: HoughLineMatrixBlobConnector.Args,
                         frameIndex: Int,
                         blobMap: [Int32: Blob]) async -> Set<BlobMapping>
{
    // Native-thread work: a Hough transform and a pixel walk per line, none of which suspends.
    await NativeWork.run {
        processSync(element: element, blobElement: blobElement, with: args,
                    frameIndex: frameIndex, blobMap: blobMap)
    }
}

/// The element's lines walked synchronously. This was a chain of `await`s on three one-value
/// actors and a set actor for every pixel of every line; the state they held is a few locals.
func processSync(element: ImageMatrixElement,
                             blobElement: ImageMatrixElement,
                             with args: HoughLineMatrixBlobConnector.Args,
                             frameIndex: Int,
                             blobMap: [Int32: Blob]) -> Set<BlobMapping>
{
    // No blob touches this element, so no line can pass over one and there is nothing to map:
    // skip the Hough transform, which is the expensive part.
    guard hasAnyBlobPixel(blobElement.image) else { return [] }

    var processedBlobs = Set<Int32>()   // blobs already seen on this element, across its lines
    var ret = Set<BlobMapping>()

    let finderArgs = HoughLineFinder.Args(imageDataBorderSize: 0,
                                          maxLineConstant: args.maxHoughLines)

    // find lines
    let finder = /*Combined*/HoughLineFinder(pixels: element.sortablePixels,
                                             bounds: element.bounds,
                                             args: finderArgs,
                                             frameIndex: frameIndex,
                                             computePixelScore: false)

    var lines = finder.lineData
    lines.sort { $0.intensityScore > $1.intensityScore }

    if lines.count > args.maxHoughLines {
        lines = Array(lines[0..<args.maxHoughLines])
    }

    // iterate over lines in order of score
    for line in lines {
        var lastSeenBlobId: Int32? = nil
        var lastSeenX: Int? = nil
        var lastSeenY: Int? = nil

        let originZeroLine = finder.originZeroLine(from: line.line)

        // find intersections of this line with this matrix element
        let intersections = element.bounds.intersections(with: originZeroLine.standardLine)

        // if we have more than one itersection, iterate through them
        if intersections.count > 1 {

            // iterate through blob data on each line
            originZeroLine.iterate(between: intersections[0],
                                   and: intersections[1],
                                   numberOfAdjecentPixels: args.sideIterationPixels)
            { x, y, direction in
                if let potentialBlobId = blobElement.intensity(atX: x, andY: y),
                   potentialBlobId < Int32.max,
                   let blob = blobMap[Int32(potentialBlobId)]
                {
                    if let seenId = lastSeenBlobId, seenId == blob.id {
                        lastSeenX = x
                        lastSeenY = y
                    }

                    // skip already seen blobs on this element iteration
                    if !processedBlobs.contains(blob.id) {

                        // for each blob encountered, keep track of it
                        processedBlobs.insert(blob.id)

                        if let previousId = lastSeenBlobId,
                           let seenX = lastSeenX,
                           let seenY = lastSeenY
                        {
                            let gap = distance(x, y, seenX, seenY)
                            //  when another blob is encountered,
                            // see how far along the line we've gotten since the last one
                            if gap < args.maxBlobDistance {
                                // if close enough, combine the blobs
                                // make a new mapping here
                                ret.insert(BlobMapping(blob.id, previousId))
                            } else {
                                // if too far, discard previous blob ref and keep track of new blob
                                lastSeenBlobId = blob.id
                            }
                        } else {
                            // no previous last seen blob, set it to this blob
                            lastSeenBlobId = blob.id
                        }
                        lastSeenX = x
                        lastSeenY = y
                    }
                }
            }
        }
    }

    return ret
}

func distance(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int) -> Double {
    let x_diff = abs(x1-x2)
    let y_diff = abs(y1-y2)
    return sqrt(Double(x_diff*x_diff)+Double(y_diff*y_diff))
}
