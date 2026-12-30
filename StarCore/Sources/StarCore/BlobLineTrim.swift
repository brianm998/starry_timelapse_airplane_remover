import Foundation
import StarCppBridge
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// trim pixels that are too far from a blobs's line
public actor BlobLineTrim {

    var blobMap: [Int32: Blob]
    let frameIndex: Int
    let maxBlobID: IntegralActor
    
    init(blobMap: [Int32: Blob], frameIndex: Int) {
        self.frameIndex = frameIndex
        self.blobMap = blobMap
        var max: Int32 = 0
        for (id, _) in blobMap { if id > max { max = id } }
        maxBlobID = IntegralActor(value: Int(max))
    }
    
    public struct Args: Sendable, Hashable, Equatable, Argable, Codable, Identifiable {
        let minBlobSize: Int          // blobs smaller than this are ignored
        let minLineLength: Double     // blobs with less line length are not processed
        let trimAmount: Double        // trim  pixels further from the line than this

        public typealias Types = ArgType
        public var id: Self { self }

        /// These args, given at the reference size, for a frame of another size.
        func scaled(by scale: FrameScale) -> Args {
            Args(minBlobSize: scale.area(minBlobSize),
                 minLineLength: scale.length(minLineLength),
                 trimAmount: scale.length(trimAmount))
        }
        
        public func description(for type: ArgType) -> String {
            switch type {
            case .minBlobSize:
                return "blobs smaller than this are ignored"
            case .minLineLength:
                return "blobs with less line length are not processed"
            case .trimAmount:
                return "trim  pixels further from the line than this"
            }
        }

        public enum ArgType: CaseIterable, Hashable {
            case minBlobSize
            case minLineLength
            case trimAmount
        }

        public func isInteger(_ type: ArgType) -> Bool {
            switch type {
            case .minLineLength:
                return false
            case .trimAmount:
                return false
            case .minBlobSize:
                return true
            }
        }
        
        public func isOptional(_ type: ArgType) -> Bool { false }
        
        public func value(for type: ArgType) -> Double? {
            switch type {
            case .minLineLength:
                return minLineLength
            case .trimAmount:
                return trimAmount
            case .minBlobSize:
                return Double(minBlobSize)
            }
        }

        public func doubleUpdate(for type: ArgType, value: Double) -> Args? {
            switch type {
            case .minLineLength:
                return Args(minBlobSize: self.minBlobSize,
                            minLineLength: value,
                            trimAmount: self.trimAmount)

            case .trimAmount:
                return Args(minBlobSize: self.minBlobSize,
                            minLineLength: self.minLineLength,
                            trimAmount: value)
            case .minBlobSize:
                return nil
            }
        }
        
        public func intUpdate(for type: ArgType, value: Int) -> Args? {
            switch type {
            case .minLineLength:
                return nil
            case .trimAmount:
                return nil
            case .minBlobSize:
                return Args(minBlobSize: value,
                            minLineLength: self.minLineLength,
                            trimAmount: self.trimAmount)
            }
        }

        public init(minBlobSize: Int,
                    minLineLength: Double,
                    trimAmount: Double)
        {
            self.minBlobSize = minBlobSize
            self.minLineLength = minLineLength
            self.trimAmount = trimAmount
        }
    }

    /// `lineBand` is how close to a blob's line a pixel must be to count toward its length.
    public func process(_ args: Args,
                        lineBand: Double = Blob.lineBand) async -> [Int32:Blob] {
        let blobMap = blobMap
        self.blobMap = await Task.detached(priority: .userInitiated) {
            var blobMap = blobMap
            // Each task numbers the blobs it makes from its own counter (the ids mean nothing
            // until the end); the real ids are handed out below, in ascending order of the
            // blob each came from. Taking them from one shared counter as tasks ran gave each
            // new blob whichever id its task happened to reach first, so the same frame could
            // number its blobs differently from run to run.
            let results = await withTaskGroup(of: (Int32, [Blob]).self) { taskGroup in
                for (id, blob) in blobMap {
                    taskGroup.addTask {
                        let provisional = IntegralActor(value: 0)
                        let made = await StarCore.process(blob,
                                                          with: args,
                                                          lineBand: lineBand,
                                                          maxBlobID: provisional,
                                                          frameIndex: self.frameIndex,
                                                          maxIterations: 10)
                        return (id, made)
                    }
                }
                var collected: [Int32: [Blob]] = [:]
                for await (id, made) in taskGroup { collected[id] = made }
                return collected
            }
            for id in results.keys.sorted() {
                for newBlob in results[id] ?? [] {
                    let newBlobID = await self.maxBlobID.increment()
                    if newBlobID < Int32.max {
                        await newBlob.update(id: Int32(newBlobID))
                        blobMap[newBlob.id] = newBlob
                    } else {
                        // avoid arithmetic overflow: put the trimmed pixels back where they came from
                        Log.w("frame \(self.frameIndex) out of blob ids in blob line trim; re-absorbing")
                        if let source = blobMap[id] { _ = await source.absorb(newBlob, always: true) }
                    }
                }
            }
            return blobMap
        }.value

        return self.blobMap
    }
}

// maybe break up the given blob into a set of other blobs, each of which is more linear
fileprivate func process(_ blob: Blob,
                         with args: BlobLineTrim.Args,
                         lineBand: Double,
                         maxBlobID: IntegralActor,
                         frameIndex: Int,
                         maxIterations: Int) async -> [Blob]
{
    // ignore small blobs
    if await blob.size() > args.minBlobSize {
        // must know the line length
        if let lineLength = await blob.lineLength(within: lineBand) {
            // line length must be big enough
            if lineLength > args.minLineLength {
                // trim that shit
                let trimmedPixels = await blob.lineTrim(by: args.trimAmount)
                if trimmedPixels.count > 0 {
                    let newBlobID = await maxBlobID.increment()
                    if newBlobID < Int32.max {

                        // iterate on this
                        
                        // make another blob from any trimmed pixels
                        let newBlob = Blob(trimmedPixels,
                                           id: Int32(newBlobID),
                                           frameIndex: frameIndex)

                        var ret = [newBlob]
                        
                        if maxIterations > 1 {
                            await ret += process(newBlob,
                                                 with: args,
                                                 lineBand: lineBand,
                                                 maxBlobID: maxBlobID,
                                                 frameIndex: frameIndex,
                                                 maxIterations: maxIterations-1)
                        }

                        return ret
                    } else {
                        // avoid arithmetic overflow
                        Log.w("frame \(frameIndex) breaking on blob line trim because max blob id \(maxBlobID) is == UInt16.max")
                        // re-absorb the trimmed pixels into the same blob
                        await blob.absorb(trimmedPixels)
                    }
                }
            } else {
                // failing here sometimes
                if Log.isEnabled(.info) {
                    let size = await blob.size()
                    let box = await blob.boundingBox()
                    Log.i("frame \(frameIndex) ignoring blob of size \(size) \(box) because lineLength \(lineLength) <= args.minLineLength \(args.minLineLength)")
                }
            }
        } else {
            if Log.isEnabled(.info) {
                let size = await blob.size()
                let box = await blob.boundingBox()
                Log.i("frame \(frameIndex) ignoring blob of size \(size) \(box) because of no lineLength")
            }
        }
    } else {
        //Log.i("frame \(frameIndex) ignoring blob of size \(await blob.size()) \(await blob.boundingBox()) because of args.minBlobSize \(args.minBlobSize)")
    }
    return []
}

