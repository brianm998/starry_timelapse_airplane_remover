import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/



public enum BlobProcessingType: Hashable,
                                Codable,
                                Equatable,
                                Identifiable
{
    public var id: Self { self }
    
    case save(FrameViewMode)
    case frameState(FrameProcessingState)
    case applyUserSlices
    case findBlobs(BlobFinder.Args)
    case linearBlobConnector(LinearBlobConnector.Args)
    case blobLineTrim(BlobLineTrim.Args)
    case blobDupeCheck(String)
    case houghLineMatrixBlobConnector(HoughLineMatrixBlobConnector.Args)
    case compactBlobIds
    case smallBlobRemover(SmallBlobRemover.Args)

    /// This step, its pixel values given at the reference size, for a frame of another size.
    func scaled(by scale: FrameScale) -> BlobProcessingType {
        switch self {
        case .findBlobs(let args):
            .findBlobs(args.scaled(by: scale))
        case .linearBlobConnector(let args):
            .linearBlobConnector(args.scaled(by: scale))
        case .blobLineTrim(let args):
            .blobLineTrim(args.scaled(by: scale))
        case .houghLineMatrixBlobConnector(let args):
            .houghLineMatrixBlobConnector(args.scaled(by: scale))
        case .smallBlobRemover(let args):
            .smallBlobRemover(args.scaled(by: scale))
        case .save, .frameState, .applyUserSlices, .blobDupeCheck, .compactBlobIds:
            self
        }
    }
}

// load and process all blobs for a frame, using a defined sequence of steps
//
// One processor can serve frames that are processed at the same time (the custom one is shared),
// so nothing about a frame is kept here: the frame is passed to each step that needs it.
public class AbstractBlobProcessor {

    /// Guards the steps (and a subclass's state that goes with them) against an edit while a frame reads them.
    internal let stateLock = NSRecursiveLock()
    private var storedSteps: [BlobProcessingType] = []

    public var steps: [BlobProcessingType] {
        get { stateLock.withLock { storedSteps } }
        set { stateLock.withLock { storedSteps = newValue } }
    }

    public var description: String { fatalError("subclasses need to override the description method") }
    
    /// The steps one `process` call runs, copied once as it starts, so an edit during the run cannot
    /// change them (or index past their end).
    internal func stepsToRun() -> [BlobProcessingType] { steps }
    
    // runs each step in sequence and returns the result
    public func process(frame: FrameAirplaneRemover,
                        within bounds: BoundingBox? = nil,
                        startingBlobID: UInt16 = 0)
      async throws -> [Int32:Blob]
    {
        // The steps (the custom ones too) hold pixel values at the reference size.  They are
        // scaled only here, so what is shown, edited and saved stays in reference pixels.
        let scale = FrameScale(width: Double(frame.width), height: Double(frame.height))
        let steps = stepsToRun().map { $0.scaled(by: scale) }
        var blobMap: [Int32:Blob] = [:]

        // align neighbor frame, subtract it, sort pixels
        let subtractionArray = try await self.setup(frame: frame)

        for step in steps {
            switch step {
                
            case .findBlobs(let args):
                Log.i("frame \(frame.frameIndex) finding blobs with startingBlobID \(startingBlobID)")
                blobMap = try await BlobFinder().process(
                  args,
                  subtractionArray: subtractionArray,
                  frame: frame,
                  within: bounds,
                  startingBlobID: startingBlobID
                )
                
            case .applyUserSlices:
                blobMap = try await applyUserSlices(blobMap, frame: frame)

            case .smallBlobRemover(let args): // no analyzer
                let remover = SmallBlobRemover(
                  blobMap: blobMap,
                  frameIndex: frame.frameIndex
                )
                await remover.process(args)
                blobMap = await remover.blobMap()

            case .blobDupeCheck(let step): // uses analyzer
                let _ = await BlobDupeCheck(
                  blobMap: blobMap,
                  width: frame.width,
                  height: frame.height,
                  frameIndex: frame.frameIndex,
                  step: step
                )
                
            case .linearBlobConnector(let args): // uses analyzer
                let connector = await LinearBlobConnector(
                  blobMap: blobMap,
                  width: frame.width,
                  height: frame.height,
                  frameIndex: frame.frameIndex
                )
                let connectorConfig = await frame.configManager.config()
                await connector.process(
                  args,
                  seedConcurrency: connectorConfig.linearConnectorSeedConcurrency,
                  neighborHops: connectorConfig.linearConnectorNeighborHops > 0
                      ? connectorConfig.linearConnectorNeighborHops : nil
                )
                blobMap = await connector.blobMap()
                
                
            case .blobLineTrim(let args): // no analyzer
                let trimmer = BlobLineTrim(
                  blobMap: blobMap,
                  frameIndex: frame.frameIndex
                )
                blobMap = await trimmer.process(args, lineBand: scale.length(Blob.lineBand))
                
                
            case .save(let imageType):
                if await frame.configManager.config().writeOutlierGroupFiles {
                    // save image
                    let fuck = imageType
                    try await frame.saveImages(for: Array(blobMap.values), as: fuck)
                }
                
            case .frameState(let processingState):
                await frame.set(state: processingState)
                
                
            case .houghLineMatrixBlobConnector(let args):
                let connector = await HoughLineMatrixBlobConnector(
                  blobMap: blobMap,
                  width: frame.width,
                  height: frame.height,
                  frameIndex: frame.frameIndex
                )
                await connector.process(args)
                blobMap = await connector.blobMap()
                
            case .compactBlobIds:
                blobMap = compactBlobIds(of: blobMap)
            }
            Log.d("frame \(frame.frameIndex) now has \(blobMap.count) blobs")
        }
        return blobMap
    }

    deinit {
        self.steps = [] // steps can have retain cycles, allow deallocation by removing them here
    }

    // Mark - internals

    // change only the ids of the blobs, so that they are all in a line from 1, onwards.
    // necessary becasuse of deleted blobs in the middle, helps to avoid UInt16 overflow
    internal func compactBlobIds(of blobMap: [Int32:Blob]) -> [Int32:Blob] {
        // ascending old id, so the renumbering is the same every run (dictionary order is not)
        let array = blobMap.sorted { $0.key < $1.key }.map { $0.value }
      //  Log.i("compactBlobIds \(array.count) blobs, \(UInt16.max-UInt16(array.count)) ids left in UInt16 space")
        var newBlobMap: [Int32:Blob] = [:]
        for (index, blob) in array.enumerated() {
            let newId = Int32(index+1) // can't use zero for blob ids
            blob.id = newId
            newBlobMap[newId] = blob
        }
        return newBlobMap
    }
    
    // slice up blobs as directed by the user
    internal func applyUserSlices(_ blobMap: [Int32:Blob],
                                  frame: FrameAirplaneRemover) async throws -> [Int32:Blob]
    {
        var newBlobs: [Int32:Blob] = blobMap
        var maxKey: Int32 = blobMap.keys.max() ?? 0

        for slice in await frame.getUserSlices() {
            // ascending id, so the new blobs are numbered the same every run
            for (key, blob) in blobMap.sorted(by: { $0.key < $1.key }) {
                guard let overlap = await slice.overlap(with: blob.boundingBox()) else { continue }
                let cut = await blob.slice(with: overlap)
                if cut.isEmpty { continue }

                // one new blob for each blob cut, so pieces of separate blobs never join
                maxKey += 1
                newBlobs[maxKey] = Blob(cut, id: maxKey, frameIndex: frame.frameIndex)

                if await blob.size() == 0 { newBlobs.removeValue(forKey: key) }
            }
        }

        return newBlobs
    }
    
    // use the subtraction image for this frame to find an initial set of blobs.
    // (the original used to be loaded here and handed to the blobber, which never read it)

    // ensure16Bits would quietly rescale a 32 bit image (x256, saturating) into garbage, so
    // refuse it here: the frame fails with an error that names it
    private static func rejectThirtyTwoBit(_ image: PixelatedImage, frameIndex: Int) throws {
        if case .thirtyTwoBit(_) = image.imageData {
            throw "frame \(frameIndex) 32 bit subtraction image is not supported here"
        }
    }

    internal func setup(frame: FrameAirplaneRemover) async throws -> [UInt16] {
        let frameIndex = frame.frameIndex
        let imageAccessor = frame.imageAccessor
      
        var subtractionArray: [UInt16] = []
        var subtractionImage: PixelatedImage?
        do {
            // try to load the image subtraction from a pre-processed file

            if var image = try await imageAccessor.load(frameIndex: frameIndex,
                                                        type: .subtraction,
                                                        atSize: .original)
            {
                Log.d("frame \(frameIndex) loaded subtraction image")
                try Self.rejectThirtyTwoBit(image, frameIndex: frameIndex)
                image = image.ensure16Bits
                subtractionImage = image
                switch image.imageData {
                case .sixteenBit(let buffer):
                    subtractionArray = Array(buffer)

                case .eightBit(_):
                    throw "frame \(frameIndex) 8 bit subtraction image is not supported here"
                case .thirtyTwoBit(_):
                    throw "frame \(frameIndex) 32 bit subtraction image is not supported here"
                }
                Log.d("frame \(frameIndex) loaded outlier amounts from subtraction image")

                try await imageAccessor.save(image,
                                             frameIndex: frameIndex,
                                             as: .subtraction,
                                             atSize: .preview, overwrite: false)
                Log.d("frame \(frameIndex) saved subtraction image preview") 
            }
        } catch {
            Log.i("frame \(frameIndex) couldn't load outlier amounts from subtraction image")
            // do the image subtraction here instead
        }
        Log.d("frame \(frameIndex)")
        if subtractionImage == nil {        
            Log.d("frame \(frameIndex) creating subtraction image") 
            var image = try await frame.loadOrCreateSubtractionImage()
            Log.d("frame \(frameIndex) created subtraction image") 
            try Self.rejectThirtyTwoBit(image, frameIndex: frameIndex)
            image = image.ensure16Bits
            subtractionImage = image
            switch image.imageData {

            case .sixteenBit(let buffer):
                subtractionArray = Array(buffer)
            case .eightBit(_):
                throw "frame \(frameIndex) 8 bit subtraction image is not supported here"
            case .thirtyTwoBit(_):
                throw "frame \(frameIndex) 32 bit subtraction image is not supported here"
            }
            Log.d("frame \(frameIndex) loaded subtractionArray with \(subtractionArray.count) items")
        }

        return subtractionArray
    }

    // re-run something repeatedly
    internal func iterate(closure: (Bool) async -> Int, max: Int = 8) async {

        var lastCount = await closure(false)
        var shouldContinue = true
        var count = 0

        while shouldContinue {
            let thisCount = await closure(true)
            if lastCount == thisCount { shouldContinue = false }
            lastCount = thisCount
            count += 1
            if count > max { shouldContinue = false }
        }
    }
}
/*
public func nextIndex(from blobMap: [UInt16:Blob]) -> UInt16? {
    for i in 1..<UInt16.max {
        if blobMap[i] == nil {
            return i
        }
    }
    return nil
}
*/
