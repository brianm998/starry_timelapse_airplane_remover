/*
This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

// https://stackoverflow.com/questions/63018581/fastest-way-to-save-structs-ios-swift
// XXX look into ContiguousBytes

import Foundation
import StarCppBridge
import logging
#if canImport(Observation)
import Observation
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

#if canImport(Observation)
@Observable
#endif
@MainActor
public class OutlierRemovalObserver {
    public init() { }
    
    public var shouldRemove: RemoveReason?

    public func set(shouldRemove: RemoveReason?) {
        self.shouldRemove = shouldRemove
    }
}

// used for both outlier groups and raw data
public protocol ClassifiableOutlierGroup {
    func decisionTreeValue(for type: OutlierGroupFeature) -> Double 
    func decisionTreeValueAsync(for type: OutlierGroupFeature) async -> Double 
}

// represents a single outler group in a frame
public actor OutlierGroup: CustomStringConvertible,
                           Hashable,
                           Equatable,
                           Comparable,
                           ClassifiableOutlierGroup
{
    nonisolated public let id: UInt16              // unique across a frame, non zero
    nonisolated public let size: UInt              // number of pixels in this outlier group
    nonisolated public let bounds: BoundingBox     // a bounding box on the image that contains this group
    nonisolated public let brightness: UInt        // the average amount per pixel of brightness over the limit 

    // Dimensions of the frame this group came from.
    //
    // Feature values are fractions of the frame (a group's width is
    // `bounds.width / imageWidth`), so the decision trees need these to mean
    // anything.  They used to be process-global `IMAGE_WIDTH`/`IMAGE_HEIGHT`
    // set once at startup, which is wrong for stard: one daemon serves many
    // sessions, each session set the globals as it opened, and two sequences
    // of different sizes open at once left the earlier one computing every
    // feature against the later one's frame.  Silently wrong numbers, not a
    // crash.  Per group, they cannot be clobbered by another sequence.
    nonisolated public let imageWidth: Double
    nonisolated public let imageHeight: Double


    // pixel value is zero if pixel is not part of group,
    // otherwise it's the amount brighter this pixel was than those in the adjecent frames 
    nonisolated public let pixels: [UInt16]        // indexed by y * bounds.width + x

    // a set of the pixels in this outlier 
    nonisolated public let pixelSet: Set<SortablePixel>
    
    nonisolated public let frameIndex: Int

    // lazy calculcated properties

    fileprivate var _line: Line? = nil
    fileprivate var lineIntensityScore: Double? = nil
    fileprivate var linePixelScore: Double? = nil

    fileprivate var lineLoaded = false
    fileprivate var shouldLoadLine = true

    public func getLineIntensityScore() async -> Double? {
        // make sure the line is loaded, otherwise no score
        if !lineLoaded { let _ = await self.line() }
        return lineIntensityScore         
    }

    public func getLinePixelScore() async -> Double? {
        // make sure the line is loaded, otherwise no score
        if !lineLoaded { let _ = await self.line() }
        return linePixelScore         
    }

    public func set(line: HoughLineFinder.LineInfo) {
        _line = line.line
        lineIntensityScore = line.intensityScore
        linePixelScore = line.pixelScore
        lineLoaded = true
    }

    public var lineFinder: CombinedHoughLineFinder {
        get async {
            makeLineFinder(args: await constants.getHoughLineFinderArgs())
        }
    }

    private func makeLineFinder(args: HoughLineFinder.Args) -> CombinedHoughLineFinder {
        CombinedHoughLineFinder(pixels: self.pixelSet.sorted { ($0.y, $0.x) < ($1.y, $1.x) },
                                bounds: self.bounds,
                                args: args,
                                frameIndex: self.frameIndex)
    }

    // how many times this group has settled what its line is, which should be at most once
    private(set) var lineSearches = 0

    public func line() async -> Line? {
        if !shouldLoadLine { return _line }

        // the only suspension, made before the group is marked as answered: a caller
        // arriving meanwhile must not be told there is no line while one is being found
        let args = await constants.getHoughLineFinderArgs()

        // another caller may have answered while this one was suspended.
        // nothing below suspends, so only one caller searches.
        if shouldLoadLine {
            shouldLoadLine = false
            lineSearches += 1
            // XXX constant to help speed up classification of large sets
            if size >= 10,
               let line = makeLineFinder(args: args).line
            {
                self.set(line: line)
            }
        }
        return _line
    }

    fileprivate var _bunchCount: Int? = nil
    fileprivate var _medianBunchSize: Int? = nil
    fileprivate var _maxBunchSize: Int? = nil
    
    public func bunchCount() -> Int {
        if let _bunchCount { return _bunchCount }

        (_bunchCount, _medianBunchSize, _maxBunchSize) =
          calculateBunchData(from: self, maxPixelDistance: maxBunchDistance)

        return _bunchCount!
    }
    
    public func medianBunchSize() -> Int {
        if let _medianBunchSize { return _medianBunchSize }

        (_bunchCount, _medianBunchSize, _maxBunchSize) =
          calculateBunchData(from: self, maxPixelDistance: maxBunchDistance)

        return _medianBunchSize!
    }
    
    public func maxBunchSize() -> Int {
        if let _maxBunchSize { return _maxBunchSize }

        (_bunchCount, _medianBunchSize, _maxBunchSize) =
          calculateBunchData(from: self, maxPixelDistance: maxBunchDistance)

        return _maxBunchSize!
    }
    
    private var _scaledBunchData: (count: Int, medianSize: Int, maxSize: Int)?

    /// The bunch data with the gap between bunches scaled to the frame, kept apart from the raw.
    func scaledBunchData() -> (count: Int, medianSize: Int, maxSize: Int) {
        if let _scaledBunchData { return _scaledBunchData }
        let factor = FrameScale(width: imageWidth, height: imageHeight).factor
        let data = calculateBunchData(from: self,
                                      maxPixelDistance: Int((Double(maxBunchDistance)*factor).rounded()))
        let ret = (count: data.0, medianSize: data.1, maxSize: data.2)
        _scaledBunchData = ret
        return ret
    }

    private var _scaledLineScores: (intensity: Double, pixel: Double)?

    /// How well the pixels fit the line, weighted by intensity and unweighted, the same at any
    /// frame size.  The raw scores are not: their weight `1/d^2`, capped inside 1px, is so sharp
    /// that where the line falls between pixel rows moves them by several percent.  This weight
    /// is smooth over `4*factor` pixels, and the sum is divided by the frame diagonal (it grows
    /// with the line's length) and by the factor (and with the pixels across it).
    func scaledLineScores() async -> (intensity: Double, pixel: Double) {
        if let _scaledLineScores { return _scaledLineScores }
        var ret = (intensity: 0.0, pixel: 0.0)
        if let line = await self.originZeroLine {
            let scale = FrameScale(width: imageWidth, height: imageHeight)
            let standardLine = line.standardLine
            let width = 4*scale.factor
            for pixel in pixelSet {
                let distance = standardLine.distanceTo(x: pixel.x, y: pixel.y)/width
                let weight = 1/(1 + distance*distance)
                ret.intensity += weight*Double(pixel.intensity)/0xFFFF
                ret.pixel += weight
            }
            let unit = scale.factor*scale.diagonal
            ret = (ret.intensity/unit, ret.pixel/unit)
        }
        _scaledLineScores = ret
        return ret
    }

    // how far away from the most dominant line in this outlier group are
    // the pixels in it, on average?
    public func averageLineVariance() async -> Double {
        if let _averageLineVariance { return _averageLineVariance }
        await setLineProperties()
        return _averageLineVariance!
    }
    fileprivate var _averageLineVariance: Double? = nil

    // on median?
    public func medianLineVariance() async -> Double {
        if let _medianLineVariance { return _medianLineVariance }
        await setLineProperties()
        return _medianLineVariance!
    }
    fileprivate var _medianLineVariance: Double? = nil

    // assumes line has 0,0 origin
    // pixels closer to the line than `inlierDistance` are the ones its length is measured over
    public func averageDistanceAndLineLength(from line: Line,
                                             inlierDistance: Double = 4) -> (Double, Double)
    {
        var minX = Int.max
        var minY = Int.max
        var maxX = 0
        var maxY = 0
        
        let standardLine = line.standardLine
        var distanceSum: Double = 0.0
        for pixel in pixelSet {

            let distance = standardLine.distanceTo(x: pixel.x, y: pixel.y)
            
            if distance < inlierDistance {
                if pixel.y < minY { minY = pixel.y }
                if pixel.x < minX { minX = pixel.x }
                if pixel.y > maxY { maxY = pixel.y }
                if pixel.x > maxX { maxX = pixel.x }
            }

            distanceSum += distance 
        }
        let xDiff = Double(maxX-minX)
        let yDiff = Double(maxY-minY)
        let totalLength = sqrt(xDiff*xDiff+yDiff*yDiff)
        
        return (distanceSum/Double(pixelSet.count), totalLength)
    }
    
    public func shouldRemove() -> RemoveReason? { _shouldRemove }

    fileprivate var _shouldRemove: RemoveReason?  // should we remove this group, and why?

    public var removeObserver: OutlierRemovalObserver?

    public func set(removeObserver: OutlierRemovalObserver) {
        self.removeObserver = removeObserver
    }

    /// The observer this group already reports to, or else `new`, which it reports to from now on.
    public func removeObserver(orSetting new: OutlierRemovalObserver) -> OutlierRemovalObserver {
        if let removeObserver { return removeObserver }
        removeObserver = new
        return new
    }

    // returns true if this new shouldRemove was different from before: the group was
    // undecided, the decision moved between the classifier and the user, or what will
    // happen to it flipped.  A classifier score that differs without flipping is the same.
    public func shouldRemove(_ shouldRemove: RemoveReason) async -> Bool {
        //Log.d("\(self) should remove \(shouldRemove) self.frame \(self.frame)")

        let didChange = _shouldRemove != shouldRemove
        
        self._shouldRemove = shouldRemove

        await removeObserver?.set(shouldRemove: shouldRemove)

        return didChange
    }

    // has to be optional so we can read OuterlierGroups as codable
    public weak var frame: FrameAirplaneRemover?

    public func set(frame: FrameAirplaneRemover) {
        self.frame = frame
    }

    private var _originZeroLine: Line?

    // a line with (0,0) origin calculated from the pixels in this group, if possible
    public var originZeroLine: Line? {
        get async {
            if let _originZeroLine { return _originZeroLine }
            if let line = await self.line() {
                _originZeroLine = originZeroLine(from: line)
            }
            return _originZeroLine
        }
    }

    public func originZeroLine(from line: Line) -> Line {
        let minX = self.bounds.min.x
        let minY = self.bounds.min.y
        let (ap1, ap2) = line.twoPoints
        return Line(point1: DoubleCoord(x: ap1.x+Double(minX),
                                        y: ap1.y+Double(minY)),
                    point2: DoubleCoord(x: ap2.x+Double(minX),
                                        y: ap2.y+Double(minY)),
                    votes: 0)
    }
    
    public init(id: UInt16,
                size: UInt,
                brightness: UInt,      // average brightness
                bounds: BoundingBox,
                frameIndex: Int,
                imageWidth: Double,
                imageHeight: Double,
                pixels: [UInt16],
                pixelSet: Set<SortablePixel>)
    {
        self.id = id
        self.size = size
        self.brightness = brightness
        self.bounds = bounds
        self.frameIndex = frameIndex
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.pixels = pixels
        self.pixelSet = pixelSet
    }

    private func setLineProperties() async {
        if let line = await self.originZeroLine {
            (self._averageLineVariance, self._medianLineVariance, _) = 
              OutlierGroup.averageMedianMaxDistance(for: pixelSet,
                                                    from: line,
                                                    with: bounds)
        } else {
            self._averageLineVariance = 0xFFFFFFFF
            self._medianLineVariance = 0xFFFFFFFF
        }
    }

    fileprivate static func averageMedianMaxDistance(for pixelSet: Set<SortablePixel>,
                                                     from line: Line,
                                                     with bounds: BoundingBox)
      -> (Double, Double, Double)
    {
        let standardLine = line.standardLine
        var distanceSum: Double = 0.0
        var distances:[Double] = []
        var max: Double = 0
        
        for pixel in pixelSet {
            // calculate how close each pixel is to this line

            let distance = standardLine.distanceTo(x: pixel.x, y: pixel.y)
            distanceSum += distance
            distances.append(distance)
            if distance > max { max = distance }
        }

        distances.sort { $0 > $1 }
        if pixelSet.count == 0 {
            return (0, 0, 0)
        } else {
            let average = distanceSum/Double(pixelSet.count)
            let median = distances[distances.count/2]
            return (average, median, max)
        }
    }

    public static func == (lhs: OutlierGroup, rhs: OutlierGroup) -> Bool {
        return lhs.id == rhs.id && lhs.frameIndex == rhs.frameIndex
    }
    
    public static func < (lhs: OutlierGroup, rhs: OutlierGroup) -> Bool {
        return lhs.id < rhs.id
    }
    
    nonisolated public var description: String {
        "outlier group \(frameIndex):\(id) size \(size) "
    }
    
    nonisolated public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(frameIndex)
        hasher.combine(pixelSet.count)
    }
    
    public func asyncHash(into hasher: inout Hasher) {
        self.hash(into: &hasher)
        if let _shouldRemove {
            hasher.combine(_shouldRemove)
        }
    }
    
    #if canImport(CoreGraphics)
    private var cachedTestImage: CGImage?

    // outputs an 8-bit alpha-only mask the same size as this outlier's bounding box:
    // 0xFF where the group has a pixel, 0 elsewhere.  That is one byte per pixel of the box.
    // The colour is set in the view layer, which paints the image as a template (alpha only).
    public func testImage() async -> CGImage? {

        // return cached version if present
        if let ret = cachedTestImage { return ret }

        let width = self.bounds.width
        let height = self.bounds.height
        if width <= 0 || height <= 0 { return nil }

        // an alpha-only bitmap context ignores its colour space (CGContext's Swift signature
        // still wants one); it owns zeroed memory, one byte per pixel
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let base = context.data
        else { return nil }

        let buffer = UnsafeMutableBufferPointer(start: base.assumingMemoryBound(to: UInt8.self),
                                                count: width*height)
        for pixel in pixelSet {
            let x = pixel.x - bounds.min.x
            let y = pixel.y - bounds.min.y
            // a pixel outside the bounds has no place in the image
            if x < 0 || x >= width || y < 0 || y >= height { continue }
            buffer[y*width + x] = 0xFF
        }

        let ret = context.makeImage()
        cachedTestImage = ret
        return ret
    }
    #endif

    // decision code moved from extension because of swift bug:
    // https://forums.swift.org/t/actor-isolation-delegates-in-extensions/60571/6

    // ordered by the list of features below
    func decisionTreeValues(for treeType: TreeType = .all) async -> [Double] {
        var ret: [Double] = []
        ret.append(Double(self.id))
        for type in OutlierGroup.decisionTreeValueTypes {
            //let t0 = Date().timeIntervalSince1970
            if type.isUsed(for: treeType) {
                ret.append(await self.decisionTreeValueAsync(for: type))
            } else {
                ret.append(0)
            }
            //let t1 = Date().timeIntervalSince1970
            //Log.i("frame \(frameIndex) group \(self) took \(t1-t0) seconds to calculate value for \(type)")
        }
        return ret
    }
    
    // the ordering of the list of values above
    static var decisionTreeValueTypes: [OutlierGroupFeature] {
        var ret = [OutlierGroupFeature](repeating: .size, count: OutlierGroupFeature.allCases.count)
        for feature in OutlierGroupFeature.allCases {
            ret[feature.sortOrder] = feature
        }
        return ret
    }

    public func decisionTreeGroupValues() async -> OutlierFeatureData {
        var rawValues = OutlierFeatureData.rawValues()
        for type in OutlierGroupFeature.allCases {
            let t0 = Date().timeIntervalSince1970
            let value = await self.decisionTreeValueAsync(for: type)
            let t1 = Date().timeIntervalSince1970
            Log.i("frame \(frameIndex) group \(self) took \(t1-t0) seconds to calculate value for \(type)")
            rawValues[type.sortOrder] = value
            //Log.d("frame \(frameIndex) type \(type) value \(value)")
        }
        return OutlierFeatureData(rawValues)
    }
    

    fileprivate var featureValueCache: [OutlierGroupFeature: Double] = [:]

    public func clearFeatureValueCache() {
        featureValueCache = [:]
        skyPersistence = nil
    }

    /// Set by `FrameAirplaneRemover.computeSkyPersistence`, which does a frame's groups together.
    public private(set) var skyPersistence: SkyPersistence?

    public func set(skyPersistence: SkyPersistence) {
        self.skyPersistence = skyPersistence
    }

    /// The stored values, worked out for this group alone if nothing has yet.
    func resolvedSkyPersistence() async -> SkyPersistence {
        if let skyPersistence { return skyPersistence }
        await frame?.computeSkyPersistence(for: [self])
        return skyPersistence ?? .unknown
    }

    nonisolated public func decisionTreeValue(for type: OutlierGroupFeature) -> Double {
//        if let value = featureValueCache[type] { return value }

        //let t0 = Date().timeIntervalSince1970

        let ret = type.decisionTreeValueSync(of: self)
        //let t1 = Date().timeIntervalSince1970
        //Log.d("group \(id) @ frame \(frameIndex) decisionTreeValue(for: \(type)) = \(ret) after \(t1-t0)s")

//        featureValueCache[type] = ret
        return ret
    }

    public func decisionTreeValueAsync(for type: OutlierGroupFeature) async -> Double {
        if let value = featureValueCache[type] { return value }

        var keep = true
        switch type {
        case .nearbyDirectOverlapScore, .boundingBoxOverlapScore,
             .neighborLineThetaScore, .neighborLineRhoScore, .neighborLineSizeScore,
             .neighborLineBrightnessScore, .neighborLineDistanceScore,
             .neighborLineThetaScoreScaled, .neighborLineRhoScoreScaled, .neighborLineSizeScoreScaled,
             .neighborLineBrightnessScoreScaled, .neighborLineDistanceScoreScaled:
            keep = await neighbourGroupsAreLoaded()
        case .skyPersistence, .skyPersistenceFraction:
            keep = skyPersistence != nil || frame != nil
        default:
            break
        }

        //let t0 = Date().timeIntervalSince1970
        let ret = await Task.detached(priority: .userInitiated) {
            await type.decisionTreeValue(of: self)
        }.value

        if keep { featureValueCache[type] = ret }
        return ret
    }

    func blob() -> Blob {
        Blob(pixelSet, id: Int32(id), frameIndex: frameIndex)
    }

    public func medianIntensity() -> UInt16 {
        if pixelSet.count == 0 { return 0 }
        if let _medianIntensity { return _medianIntensity }
        let intensities = pixelSet.map { $0.uInt16Value }
        if intensities.count == 0 {
            _medianIntensity = 0
            return 0
        }
        let ret = intensities.sorted()[intensities.count/2]
        _medianIntensity = ret
        return ret
    }

    public func maxIntensity() -> UInt16 {
        if pixelSet.count == 0 { return 0 }
        if let _maxIntensity { return _maxIntensity }
        var ret: UInt16 = 0
        for pixel in pixelSet {
            if pixel.uInt16Value > ret { ret = pixel.uInt16Value }
        }
        _maxIntensity = ret
        return ret
    }

    fileprivate var _maxIntensity: UInt16?
    fileprivate var _medianIntensity: UInt16?
    fileprivate var _neighborLineScores: NeighborLineScores?

    public func set(neighborLineScores: NeighborLineScores) {
        _neighborLineScores = neighborLineScores
    }
    
    public var neighboringThetaScore: Double {
        get async { await neighborLineScores.thetaScore }
    }

    public var neighboringRhoScore: Double {
        get async { await neighborLineScores.rhoScore }
    }

    public var neighboringSizeScore: Double {
        get async { await neighborLineScores.sizeScore }
    }

    public var neighboringBrightnessScore: Double {
        get async { await neighborLineScores.brightnessScore }
    }

    public var neighboringDistanceScore: Double {
        get async { await neighborLineScores.distanceScore }
    }

    fileprivate var _scaledNeighborLineScores: NeighborLineScores?

    public var scaledNeighboringThetaScore: Double {
        get async { await scaledNeighborLineScores.thetaScore }
    }

    public var scaledNeighboringRhoScore: Double {
        get async { await scaledNeighborLineScores.rhoScore }
    }

    public var scaledNeighboringSizeScore: Double {
        get async { await scaledNeighborLineScores.sizeScore }
    }

    public var scaledNeighboringBrightnessScore: Double {
        get async { await scaledNeighborLineScores.brightnessScore }
    }

    public var scaledNeighboringDistanceScore: Double {
        get async { await scaledNeighborLineScores.distanceScore }
    }

    /// Whether every frame next to this group's frame has its outlier groups in memory.  A value
    /// worked out while one does not is missing that side, so it is not kept.  The first and last
    /// frames have only one neighbour, and nothing is missing on the other side.
    private func neighbourGroupsAreLoaded() async -> Bool {
        guard let frame = self.frame else { return false }
        if let previous = await frame.getPreviousFrame(),
           await previous.getOutlierGroups() == nil { return false }
        if let next = await frame.getNextFrame(),
           await next.getOutlierGroups() == nil { return false }
        return true
    }

    // collect a bunch of scores related to nearby outliers in neighboring frames
    private var neighborLineScores: NeighborLineScores {
        get async {
            if let _neighborLineScores { return _neighborLineScores }
            // asked before the scores are worked out, which reads the neighbours
            let complete = await neighbourGroupsAreLoaded()
            let scores = await calculatedNeighborLineScores(factor: 1)
            if complete { _neighborLineScores = scores }
            return scores
        }
    }

    // the same, with every pixel distance scaled to the frame
    private var scaledNeighborLineScores: NeighborLineScores {
        get async {
            if let _scaledNeighborLineScores { return _scaledNeighborLineScores }
            let complete = await neighbourGroupsAreLoaded()
            let factor = FrameScale(width: imageWidth, height: imageHeight).factor
            let scores = await calculatedNeighborLineScores(factor: factor)
            if complete { _scaledNeighborLineScores = scores }
            return scores
        }
    }

    /// The first and last frames have no neighbour on one side, which counts as a neighbour
    /// with no groups.  A neighbour that exists but has not loaded its groups is incomplete,
    /// and the scores are all zeros.  `factor` multiplies the pixel distances, 1 for the raw ones.
    private func calculatedNeighborLineScores(factor: Double) async -> NeighborLineScores {
        guard let frame = self.frame,
              let originalGroupLine = await self.originZeroLine
        else { return NeighborLineScores() } // all zeros

        var previousOutlierGroups: OutlierGroups?
        if let previousFrame = await frame.getPreviousFrame() {
            guard let groups = await previousFrame.getOutlierGroups() else { return NeighborLineScores() }
            previousOutlierGroups = groups
        }
        var nextOutlierGroups: OutlierGroups?
        if let nextFrame = await frame.getNextFrame() {
            guard let groups = await nextFrame.getOutlierGroups() else { return NeighborLineScores() }
            nextOutlierGroups = groups
        }

        var previousOutlierImage: FrameHolder?
        if let previousOutlierGroups {
            previousOutlierImage = FrameHolder(await previousOutlierGroups.outlierImageDataFunc(),
                                               width: frame.width, height: frame.height)
        }
        var nextOutlierImage: FrameHolder?
        if let nextOutlierGroups {
            nextOutlierImage = FrameHolder(await nextOutlierGroups.outlierImageDataFunc(),
                                           width: frame.width, height: frame.height)
        }

        return await StarCore.neighborLineScores(of: self,
                                                 width: frame.width,
                                                 height: frame.height,
                                                 with: previousOutlierGroups,
                                                 and: nextOutlierGroups,
                                                 previousOutlierImage: previousOutlierImage,
                                                 nextOutlierImage: nextOutlierImage,
                                                 originalGroupLine: originalGroupLine,
                                                 iterationWidthPixels: max(1, Int((8*factor).rounded())),
                                                 maxInnerDistance: 12*factor,
                                                 maxOuterDistance: 60*factor,
                                                 maxRhoDistance: 100*factor,
                                                 distanceUnit: factor)
    }
}

public func neighborLineScores(of group: OutlierGroup,
                               width: Int,
                               height: Int,
                               with previousOutlierGroups: OutlierGroups?,
                               and nextOutlierGroups: OutlierGroups?,
                               previousOutlierImage: FrameHolder?,
                               nextOutlierImage: FrameHolder?,
                               originalGroupLine: Line,
                               // how far to iderate perpendicular to the line
                               iterationWidthPixels: Int = 8,
                               // how far to iterate inside the bounding box
                               maxInnerDistance: Double = 12.0,
                               // how far to iterate outside the bounding box
                               maxOuterDistance: Double = 60.0,
                               // rho difference at which the rho score reaches zero
                               maxRhoDistance: Double = 100.0,
                               // the edge distance that scores 1, in pixels
                               distanceUnit: Double = 1.0)
  async -> NeighborLineScores
{
    var scores = NeighborLineScores()

    // XXX XXX XXX
    //if true { return scores }
    // XXX XXX XXX
    /*

     calculate a score which gives a larger value if there is one or more
     lines in neighboring frames which match, given some criteria:

     - rho diff
     - theta diff
     - bounding box distance

     iterate along the blob line similar to the BlobLineExtender,
     but on neighboring frames.

     grab a set of outliers from each neighorbing frame along the iteration line

     */


    var previousNeighbors: Set<UInt16> = []
    var nextNeighbors: Set<UInt16> = []


    let groupBounds = group.bounds
    let groupSize = group.size
    let groupMedianIntensity = await group.medianIntensity()

    var iterationCount = 0

    let intersections = group.bounds.intersections(with: originalGroupLine.standardLine)
    if intersections.count > 1 {
        // walk both directions from both ends of the group, measuring from the end the walk started at
        for start in intersections.prefix(2) {
            for direction in [IterationDirection.forwards, .backwards] {
                originalGroupLine.iterate(direction,
                                          from: start,
                                          numberOfAdjecentPixels: iterationWidthPixels)
                { x, y, orientation in
                    if x < 0 || y < 0 || x >= width || y >= height { return false }

                    let distance = start.distance(to: x, and: y)
                    if distance > maxInnerDistance,
                       groupBounds.contains(x: x, y: y) { return false }
                    if distance > maxOuterDistance { return false }

                    if let previousId = previousOutlierImage?.value(at: x, and: y),
                       previousId != 0 { previousNeighbors.insert(previousId) }
                    if let nextId = nextOutlierImage?.value(at: x, and: y),
                       nextId != 0 { nextNeighbors.insert(nextId) }
                    iterationCount += 1
                    return true
                }
            }
        }
    }

    // here we have a set of previousNeighbors and nextNeighbors

    /*
     compute the score to be maximal when there is a nearby group that:
     - has a close line theta and rho
     - is closer rather than farther away
     - tends towards zero when they are farther away
     
     theta score is 1 if they are parallel, 0 if they are perpendicular
     rho score is 1 if they are identical, decreases with square of distance
     distance score is 1 if they touch, decreases with square of distance
     size score is 1 if they are the same size, smallest / largest otherwise
     
     final score per outlying group is muliple of all

     final score is sum of all outying group matches
     */

    //Log.d("frame \(self.frameIndex) found \(previousNeighbors.count) previousNeighbors and  \(nextNeighbors.count) nextNeighbors for group \(self) iterationCount \(iterationCount)")
    
    for previousId in previousNeighbors {
        if let previousOutlier = await previousOutlierGroups?.get(with: previousId),
           let previousOutlierLine = await previousOutlier.originZeroLine
        {
            let otherGroupMedianIntensiy = await previousOutlier.medianIntensity()
            scores = scores + scoresOf(originalGroupLine: originalGroupLine,
                                       previousOutlierLine: previousOutlierLine,
                                       groupBounds: groupBounds,
                                       groupSize: groupSize,
                                       groupMedianIntensity: groupMedianIntensity,
                                       otherOutlier: previousOutlier,
                                       otherGroupMedianIntensiy: otherGroupMedianIntensiy,
                                       maxRhoDistance: maxRhoDistance,
                                       distanceUnit: distanceUnit)
        }
    }
    
    for nextId in nextNeighbors {
        if let nextOutlier = await nextOutlierGroups?.get(with: nextId),
           let nextOutlierLine = await nextOutlier.originZeroLine
        {
            let otherGroupMedianIntensiy = await nextOutlier.medianIntensity()
            scores = scores + scoresOf(originalGroupLine: originalGroupLine,
                                       previousOutlierLine: nextOutlierLine,
                                       groupBounds: groupBounds,
                                       groupSize: groupSize,
                                       groupMedianIntensity: groupMedianIntensity,
                                       otherOutlier: nextOutlier,
                                       otherGroupMedianIntensiy: otherGroupMedianIntensiy,
                                       maxRhoDistance: maxRhoDistance,
                                       distanceUnit: distanceUnit)
        }
    }
    return scores
}

fileprivate func scoresOf(originalGroupLine: Line,
                          previousOutlierLine: Line,
                          groupBounds: BoundingBox,
                          groupSize: UInt,
                          groupMedianIntensity: UInt16,
                          otherOutlier: OutlierGroup,
                          otherGroupMedianIntensiy: UInt16,
                          maxRhoDistance: Double,
                          distanceUnit: Double) -> NeighborLineScores
{
    // calculate size score
    // 1 if they are the same, trending towards zero as they diverge
    var sizeScore = 0.0
    if otherOutlier.size > groupSize {
        sizeScore = Double(groupSize) / Double(otherOutlier.size)
    } else {
        sizeScore = Double(otherOutlier.size) / Double(groupSize)
    }

    // calculate brightness score
    // 1 if they are the same, trending towards zero as they diverge
    var brightnessScore = 0.0
    if otherGroupMedianIntensiy > groupMedianIntensity {
        brightnessScore = Double(groupMedianIntensity)/Double(otherGroupMedianIntensiy)
    } else {
        brightnessScore = Double(otherGroupMedianIntensiy)/Double(groupMedianIntensity)
    }

    // calculate distance score
    var edgeDistance = groupBounds.edgeDistance(to: otherOutlier.bounds)/distanceUnit
    if edgeDistance < 1 { edgeDistance = 1 }

    // 1 if they are close, trending towards zero as they diverge
    let distanceScore = 1/edgeDistance
    
    return NeighborLineScores(thetaScore: thetaScore(of: originalGroupLine,
                                                     and: previousOutlierLine),
                              rhoScore: rhoScore(of: originalGroupLine,
                                                 and: previousOutlierLine,
                                                 maxDistance: maxRhoDistance),
                              sizeScore: sizeScore,
                              brightnessScore: brightnessScore,
                              distanceScore: distanceScore)
}

fileprivate func thetaScore(of line1: Line, and line2: Line) -> Double {
    // theta score is 1 if they are parallel, 0 if they are perpendicular
    
    var theta1 = line1.theta
    var theta2 = line2.theta

    if theta1 < 0 { theta1 += 360 }
    if theta2 < 0 { theta2 += 360 }

    // thetas are now both positive
    
    var thetaDiff = abs(theta1-theta2)

    if thetaDiff > 180 { thetaDiff = 360-thetaDiff }
    // thetaDiff is now between 0 and 180

    if thetaDiff > 90 { thetaDiff = 180-thetaDiff }

    // thetaDiff is now between 0 and 90
    
    // 1 if thetaDiff == 0
    // 0 if thetaDiff == 90
    let thetaScore = (90-thetaDiff)/90
    
    return thetaScore
}

fileprivate func rhoScore(of line1: Line, and line2: Line, maxDistance: Double) -> Double {

    // rho score is 1 if they are identical, zero if maxDistance pixels away or more
    var distance = abs(line1.rho - line2.rho)
    if distance > maxDistance { distance = maxDistance }
    let rhoScore = (maxDistance-distance)/maxDistance
    
    return rhoScore
}

