/*
 CombinedHorizonDetector.swift — Combined horizon detection with Random Walker refinement.

 Runs multiple base methods (Otsu, DP, SIOX), median-combines the results
 with outlier filtering, then refines through a Random Walker solver.

 This is the best-performing horizon detection pipeline as measured by the
 horizon_test_bench benchmark across 229 test images spanning nighttime noise,
 dawn/sunrise transitions, and tree-filled horizons.
*/

import Foundation
import StarCppBridge
import StarCpp
import logging

/// Combined horizon detection: run base methods, median-combine, RW-refine.
public enum CombinedHorizonDetector {

    /// Default parameters for the combined detector.
    public struct Params: Sendable {
        /// Maximum dimension for base method processing (Otsu, DP, SIOX).
        public var baseWorkingSize: Int = 512

        /// Whether the flat-run repair may chain 1px-flat steps into a staircase (a9-1).  The
        /// temporal detector's guess turns it off: on a7sii it flattened real terrain.  Off, it
        /// also skips the edge-ledge repair (`repairEdgeLedges`) and, in `boundedBySeed`, the
        /// per-frame rules for a walker that left the seed's band.
        public var chainStairSteps: Bool = true

        /// Brush radii to try for Random Walker refinement.
        /// Multiple radii are tested and the best-scoring result is kept.
        public var brushRadii: [Int] = [40, 80, 160]

        /// Random Walker beta (edge weight sensitivity).
        public var rwBeta: Double = 90.0

        /// Random Walker maximum working width.
        public var rwMaxWorkingWidth: Int32 = 4096

        /// Outlier threshold for median combining: values deviating more
        /// than this from the initial median are excluded.
        public var outlierThreshold: Int = 80

        /// SIOX band search range (fractions of image height).
        ///
        /// The bottom used to be 0.85, and DP's, the gradient profile's and the texture
        /// method's 0.95: a horizon lower in the frame than that could not be found by them at
        /// all, so they returned the best line *inside* their band — somewhere in the sky —
        /// with full confidence.  Night timelapse is shot with the camera aimed up, and lower
        /// horizons are common: on the a9 01_18 aurora sequence the ground is a strip in the
        /// bottom 3-6% of the frame for at least 180 consecutive frames, and every one of them
        /// was detected 30-60% of the frame too high.  At 0.99 all 180 come out right, and over
        /// 106 painted frames of six moving sequences the mean error falls 8.25% → 0.60% on
        /// that sequence and moves by no more than 0.02% on the other five.  A line pressed
        /// against the bottom edge is still caught, by `horizonConfidence`'s edge term.
        public var sioxBandTopFraction: Double = 0.15
        public var sioxBandBottomFraction: Double = 0.99

        /// The band DP, the gradient profile and the texture method search when there is no
        /// prior (fractions of image height).  See `sioxBandBottomFraction` for the bottom.
        public var searchTopFraction: Double = 0.05
        public var searchBottomFraction: Double = 0.99

        /// DP grid search parameters.
        public var dpLambdas: [Double] = [1.0, 1.5, 2.0, 3.0]
        public var dpSobelWeights: [Double] = [0.2, 0.6, 1.0]
        public var dpCannyWeights: [Double] = [0.2, 0.6, 1.0]

        public init() {}
    }

    // MARK: - Prior

    /// Where the horizon is already believed to be, and how far either side of that the
    /// detector is allowed to look.
    ///
    /// On a moving sequence this comes from the user's painted reference horizons, carried
    /// into this frame by the measured ground motion.  It changes the question each base
    /// method is answering from "where in this 4000-row frame is the strongest sky/ground
    /// boundary" — which on a snowy ridge under an aurora they answer wrong by up to 1500 px —
    /// to "which of the edges in this 200-row band is it".
    ///
    /// It is a *constraint*, not an answer: the whole point of still running detection is that
    /// the prior is a smooth line carried from another frame and the real ridge has detail the
    /// references were painted too coarsely to hold.
    public struct Prior: Sendable {
        /// Expected horizon Y per column, in full-resolution image coordinates.
        public let yPerColumn: [Int?]
        /// How far above and below `yPerColumn` the true horizon may be.
        public let searchRadius: Int

        public init(yPerColumn: [Int?], searchRadius: Int) {
            self.yPerColumn = yPerColumn
            self.searchRadius = searchRadius
        }

        var definedY: [Int] { yPerColumn.compactMap { $0 } }

        /// The prior's band as fractions of image height, for the base methods that take one.
        /// Widened by the search radius at both ends and clamped into `[0, 1]`.
        func searchFractions(imageHeight: Int) -> (top: Double, bottom: Double)? {
            let ys = definedY
            guard !ys.isEmpty, imageHeight > 0 else { return nil }
            let top = Double(ys.min()! - searchRadius) / Double(imageHeight)
            let bottom = Double(ys.max()! + searchRadius) / Double(imageHeight)
            let clampedTop = max(0.0, min(0.98, top))
            let clampedBottom = max(clampedTop + 0.02, min(1.0, bottom))
            return (clampedTop, clampedBottom)
        }
    }

    // MARK: - Working-size entry point

    /// `detect(image:)` on a copy of `original` shrunk to
    /// `TemporalHorizonDetector.workingWidth`, answered at full size.  This is the unguided
    /// per-frame detection star ships; `horizon_test_bench corpus-eval` calls it too, so
    /// what is scored is what runs.  `label` names the image in an error.
    ///
    /// Smaller is better here, not just cheaper.  The detector's base methods already work at
    /// 512 px whatever they are given, but its Random Walker refines in bands whose brush radii
    /// are fixed pixel counts — 40, 80 and 160 — so at 6000 px wide they are a sliver of the
    /// frame and at 1600 a useful search.  Over 106 painted frames of six moving sequences,
    /// with no references to guide it and the same search band either way, the mean error per
    /// sequence went 1.23% → 0.38%, 1.65% → 0.60%, 1.11% → 0.35%, 0.84% → 0.62% and
    /// 0.90% → 0.87%, and the worst single frame 7.7% → 2.5%.  The one sequence it made worse
    /// moved 0.05% → 0.10%: two pixels to four.
    ///
    /// The answer is scaled straight back up.  Unlike `HorizonBoundaryRefiner`'s, the
    /// detector's rows measured unbiased: moving them up a working row only added error.
    public static func detectAtWorkingSize(
        image original: PixelatedImage,
        label: String = "image",
        params: Params = Params()
    ) async throws -> HorizonMask {
        guard let working = try await NativeWork.runUnlessCancelled({ TemporalHorizonDetector.workingImage(of: original) }),
              working.width < original.width
        else {
            return try await detect(image: original, params: params)
        }
        let mask = try await detect(image: working, params: params)
        let rows = extractHorizonY(from: mask.image)
        let fullWidth = original.width, fullHeight = original.height
        let scaleY = Double(fullHeight) / Double(working.height)
        let full: [Int?] = (0..<fullWidth).map { x in
            let source = min(working.width - 1, x * working.width / fullWidth)
            return rows[source].map { min(fullHeight, Int((Double($0) * scaleY).rounded())) }
        }
        guard let fullMask = PixelatedImage(mat: PixelatedImageBridge.binaryHorizonMask(
                width: Int32(fullWidth), height: Int32(fullHeight), horizonY: full)),
              let horizonMask = HorizonMask(fullMask)
        else {
            throw "\(label) cannot build a full-size mask from the working-size detection"
        }
        return horizonMask
    }

    // MARK: - Main entry point

    /// Run the full combined+RW pipeline on an image.
    /// Returns a HorizonMask with the detected horizon.
    ///
    /// `prior`, when given, narrows every base method's search to the band it describes,
    /// discards any method whose answer lands outside that band anyway, and bounds the
    /// combined curve before it seeds the Random Walker.  Without one the behaviour is
    /// exactly as before.
    public static func detect(
        image: PixelatedImage,
        params: Params = Params(),
        prior: Prior? = nil
    ) async throws -> HorizonMask {
        let imgW = image.width
        let imgH = image.height

        // Scale down for base method processing
        let (unsuppressed, _, _) = scaleForProcessing(image, maxDim: params.baseWorkingSize)
        // Point stars are not structure: left in, a dense star field gives every base method
        // a "ground" of its own (a7riii aurora per-frame put the line at 12% of height).
        let scaled = withoutPointStars(unsuppressed, radius: starSuppressionRadius)
        let sW = scaled.width
        let sH = scaled.height

        // Whole-image defaults unless a prior says otherwise.  These are the values each
        // base method already had baked in as its own default.
        let band = prior?.searchFractions(imageHeight: imgH)
        let searchTop = band?.top ?? params.searchTopFraction
        let searchBottom = band?.bottom ?? params.searchBottomFraction
        var bandedParams = params
        if let band {
            bandedParams.sioxBandTopFraction = band.top
            bandedParams.sioxBandBottomFraction = band.bottom
            Log.i("CombinedHorizonDetector: prior bands the search to "
                    + "[\(String(format: "%.3f", band.top)), \(String(format: "%.3f", band.bottom))] "
                    + "of height (rows \(Int(band.top * Double(imgH)))-\(Int(band.bottom * Double(imgH))))")
        }

        Log.i("CombinedHorizonDetector: image \(imgW)x\(imgH), working \(sW)x\(sH)")

        // Run base methods in parallel
        //
        // The four that are plain loops over pixels run through `NativeWork`: each is
        // seconds of single-threaded CPU, and run directly in this async function they
        // each parked a cooperative-pool thread for that long. Otsu stays here because
        // it awaits `horizonMask`, an async API of its own.
        async let otsuResult = runOtsu(scaled: scaled, image: image, prior: prior)
        let dpParams = bandedParams
        // Unguided per-frame only: the temporal guess and a prior's band keep the old choice.
        let dpByEdgeSupport = params.chainStairSteps && prior == nil
        async let dpResult = NativeWork.runUnlessCancelled {
            runDP(scaled: scaled, image: image, params: dpParams,
                  searchTopFraction: searchTop,
                  searchBottomFraction: searchBottom,
                  byEdgeSupport: dpByEdgeSupport)
        }
        async let sioxTask = NativeWork.runUnlessCancelled {
            runSIOX(scaled: scaled, image: image, params: dpParams)
        }
        async let gradTask = NativeWork.runUnlessCancelled {
            runGradProfile(scaled: scaled, image: image,
                           searchTopFraction: searchTop,
                           searchBottomFraction: searchBottom)
        }
        async let texTask = NativeWork.runUnlessCancelled {
            runTexture(scaled: scaled, image: image,
                       searchTopFraction: searchTop,
                       searchBottomFraction: searchBottom)
        }

        let otsuY = await otsuResult
        let dpY = try await dpResult
        let sioxResult = try await sioxTask
        let gradResult = try await gradTask
        let texResult = try await texTask

        // Log base method results
        let otsuDefined = otsuY?.compactMap({ $0 }).count ?? 0
        let dpDefined = dpY?.compactMap({ $0 }).count ?? 0
        let sioxDefined = sioxResult.compactMap({ $0 }).count
        let gradDefined = gradResult.compactMap({ $0 }).count
        let texDefined = texResult.compactMap({ $0 }).count
        Log.i("CombinedHorizonDetector: base methods — " +
              "otsu=\(otsuDefined)/\(imgW) dp=\(dpDefined)/\(imgW) siox=\(sioxDefined)/\(imgW) " +
              "grad=\(gradDefined)/\(imgW) tex=\(texDefined)/\(imgW) columns")

        // Confidence-weighted combine with outlier filtering.
        // Each base method gets a confidence score based on smoothness,
        // coverage, and plausibility. Methods with higher confidence
        // contribute more to the final horizon Y at each column.
        struct WeightedMethod {
            let name: String
            let horizonY: [Int?]
            let confidence: Double
        }

        var methods: [WeightedMethod] = []

        if let y = otsuY {
            let conf = horizonConfidence(y, imageHeight: imgH)
            if conf > 0.05 {
                methods.append(WeightedMethod(name: "otsu", horizonY: y, confidence: conf))
                Log.d("CombinedHorizonDetector: Otsu confidence=\(String(format: "%.3f", conf))")
            } else {
                Log.w("CombinedHorizonDetector: Otsu excluded (confidence=\(String(format: "%.3f", conf)))")
            }
        }
        if let y = dpY {
            let conf = horizonConfidence(y, imageHeight: imgH)
            if conf > 0.05 {
                methods.append(WeightedMethod(name: "dp", horizonY: y, confidence: conf))
                Log.d("CombinedHorizonDetector: DP confidence=\(String(format: "%.3f", conf))")
            } else {
                Log.w("CombinedHorizonDetector: DP excluded (confidence=\(String(format: "%.3f", conf)))")
            }
        }
        do {
            let conf = horizonConfidence(sioxResult, imageHeight: imgH)
            if conf > 0.05 {
                methods.append(WeightedMethod(name: "siox", horizonY: sioxResult, confidence: conf))
                Log.d("CombinedHorizonDetector: SIOX confidence=\(String(format: "%.3f", conf))")
            } else {
                Log.w("CombinedHorizonDetector: SIOX excluded (confidence=\(String(format: "%.3f", conf)))")
            }
        }
        do {
            let conf = horizonConfidence(gradResult, imageHeight: imgH)
            if conf > 0.05 {
                methods.append(WeightedMethod(name: "grad", horizonY: gradResult, confidence: conf))
                Log.d("CombinedHorizonDetector: Grad confidence=\(String(format: "%.3f", conf))")
            } else {
                Log.w("CombinedHorizonDetector: Grad excluded (confidence=\(String(format: "%.3f", conf)))")
            }
        }
        do {
            let conf = horizonConfidence(texResult, imageHeight: imgH)
            if conf > 0.05 {
                methods.append(WeightedMethod(name: "tex", horizonY: texResult, confidence: conf))
                Log.d("CombinedHorizonDetector: Tex confidence=\(String(format: "%.3f", conf))")
            } else {
                Log.w("CombinedHorizonDetector: Tex excluded (confidence=\(String(format: "%.3f", conf)))")
            }
        }
        // If all methods were excluded, fall back to using them all with equal weight
        if methods.isEmpty {
            Log.w("CombinedHorizonDetector: all base methods low-confidence, using all")
            if let y = otsuY { methods.append(WeightedMethod(name: "otsu", horizonY: y, confidence: 1.0)) }
            if let y = dpY { methods.append(WeightedMethod(name: "dp", horizonY: y, confidence: 1.0)) }
            methods.append(WeightedMethod(name: "siox", horizonY: sioxResult, confidence: 1.0))
            methods.append(WeightedMethod(name: "grad", horizonY: gradResult, confidence: 1.0))
            methods.append(WeightedMethod(name: "tex", horizonY: texResult, confidence: 1.0))
            // Answers jammed against the frame edge are the frame boundary, not a skyline;
            // do not let them outvote the rest in the fallback.
            let inFrame = methods.filter { !isEdgeJammed($0.horizonY, imageHeight: imgH) }
            if !inFrame.isEmpty { methods = inFrame }
        }

        guard !methods.isEmpty else {
            throw "CombinedHorizonDetector: all base methods failed"
        }

        // A method whose line hugs the top of the unguided search band found nothing and
        // returned the band edge.  Drop those while any other method survives.  Not applied
        // under a prior (its band top is the prior's, and a line there can be real).
        if band == nil {
            let placed = methods.filter {
                !isBandTopJammed($0.horizonY, imageHeight: imgH, searchTopFraction: searchTop)
            }
            if !placed.isEmpty && placed.count < methods.count {
                let dropped = methods.filter { m in !placed.contains { $0.name == m.name } }
                Log.w("CombinedHorizonDetector: dropped band-top-jammed "
                        + dropped.map { $0.name }.joined(separator: ", "))
                methods = placed
            }
        }

        // Weight each method by how much of it landed inside the prior's band, and drop the
        // ones that mostly did not.  Banding the search is not enough on its own: a method
        // that finds no edge in the band still returns *something* — the band's own edge, or
        // a cloud base — and confidence scores it on smoothness and coverage, which a wrong
        // answer can have in full.
        if let prior {
            let scored = methods.map { ($0, priorAgreement($0.horizonY, prior: prior)) }
            let kept = scored.filter { $0.1 > 0.1 }
            for (method, agreement) in scored where agreement <= 0.1 {
                Log.w("CombinedHorizonDetector: \(method.name) excluded — only "
                        + "\(String(format: "%.0f%%", agreement * 100)) of it lands within "
                        + "\(prior.searchRadius)px of the prior")
            }
            if kept.isEmpty {
                // Every method found the wrong edge.  The prior is what is left, and it is a
                // far better answer than the best of five wrong ones.
                Log.w("CombinedHorizonDetector: no base method agrees with the prior — using the prior")
                methods = [WeightedMethod(name: "prior", horizonY: prior.yPerColumn, confidence: 1.0)]
            } else {
                methods = kept.map {
                    WeightedMethod(name: $0.0.name, horizonY: $0.0.horizonY,
                                   confidence: $0.0.confidence * $0.1)
                }
            }
        }

        var combinedY = confidenceWeightedCombine(
            methods.map { ($0.horizonY, $0.confidence) },
            outlierThreshold: params.outlierThreshold,
            imageHeight: imgH
        )

        // Bound what seeds the Random Walker.  A surviving method can still be wrong in a
        // patch of columns, and the RW grows its answer out of this line: a seed band placed
        // over the wrong edge produces a confidently wrong mask, which is the failure that
        // reaches the user.  Columns with no combined answer take the prior outright, so the
        // walker is seeded across the full width.
        if let prior {
            combinedY = boundedByPrior(combinedY, prior: prior)
        }

        // Over black ground the base methods can all sit on cloud edges well above the ridge
        // (decision 4726).  Per-frame only, like the rules in `boundedBySeed`.
        var trustedRidge: [Int]? = nil
        if params.chainStairSteps && prior == nil,
           let ridge = try await NativeWork.runUnlessCancelled({ HorizonGroundRidge.estimate(image: image) }) {
            let lowered = HorizonGroundRidge.loweredSeed(combinedY, ridge: ridge, imageHeight: imgH)
            if lowered != combinedY {
                Log.i("CombinedHorizonDetector: seed lowered onto the ridge over the black ground")
                combinedY = lowered
                trustedRidge = ridge
            }
        }

        Log.i("CombinedHorizonDetector: combined using \(methods.map { "\($0.name)(\(String(format: "%.2f", $0.confidence)))" }.joined(separator: ", "))")

        // Try each brush radius and pick the best result
        var bestMask: PixelatedImage? = nil
        var bestScore: Double = -1

        // The Random Walker solves are single-threaded, one per brush radius, and nothing
        // couples them: run them side by side on native threads, then pick in the
        // configured order so ties break exactly as the serial loop did.
        let radii = params.brushRadii
        let rwBeta = params.rwBeta
        let rwWidth = params.rwMaxWorkingWidth
        let seedY = combinedY
        // Each brush yields its per-column horizon; the full-resolution mask is built only for the
        // winner, since scoring reads nothing but those columns.
        let horizons: [[Int?]] = try await withThrowingTaskGroup(of: (Int, [Int?]).self) { group in
            for (index, brush) in radii.enumerated() {
                group.addTask {
                    (index, try await NativeWork.runUnlessCancelled {
                        runRandomWalker(image: image, baseHorizonY: seedY, brushRadius: brush,
                                        beta: rwBeta, maxWorkingWidth: rwWidth)
                    })
                }
            }
            var collected: [(Int, [Int?])] = []
            for try await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }.map { $0.1 }
        }

        var bestHorizon: [Int?]? = nil
        for (index, horizonY) in horizons.enumerated() {
            let brush = radii[index]
            // Score by horizon quality: smoothness + coverage
            let score = selfScore(horizonY: horizonY, imageHeight: imgH)
            Log.d("CombinedHorizonDetector: brush=\(brush) selfScore=\(String(format: "%.4f", score))")

            if score > bestScore {
                bestScore = score
                bestHorizon = horizonY
            }
        }
        if var bestHorizon {
            if params.chainStairSteps && prior == nil {
                // Not DP: its near-flat line is the degenerate answer among the base methods.
                bestHorizon = recoverFallenWalker(bestHorizon, walkers: horizons, seed: seedY,
                                                  witnesses: [otsuY ?? [], sioxResult, gradResult, texResult],
                                                  imageHeight: imgH)
            }
            // Not under a prior: there the seed is bounded to it, and the walker must stay
            // within the band of that seed.
            let bounded = boundedBySeed(bestHorizon, seed: seedY, imageHeight: imgH,
                                        perFrame: params.chainStairSteps && prior == nil)
            // The walker climbs from a dim ridge into the glow above it.
            let held = trustedRidge.map { HorizonGroundRidge.held(bounded, onOrBelow: $0) } ?? bounded
            let guarded = suppressSpikes(held, imageWidth: imgW, imageHeight: imgH,
                                        chainSteps: params.chainStairSteps)
            bestMask = PixelatedImage(mat: PixelatedImageBridge.binaryHorizonMask(
              width: Int32(imgW), height: Int32(imgH), horizonY: guarded))
        }

        guard let finalMask = bestMask else {
            throw "CombinedHorizonDetector: RW produced no valid mask"
        }

        guard let horizonMask = HorizonMask(finalMask) else {
            throw "CombinedHorizonDetector: cannot compute bounds from mask"
        }

        Log.i("CombinedHorizonDetector: done, horizon Y range [\(horizonMask.horizonTopY)..\(horizonMask.horizonBottomY)]")
        return horizonMask
    }

    /// How many base methods must stand by the seed, within half its band, for
    /// `recoverFallenWalker` to take the seed's side.
    static let fallenWalkerWitnesses = 2

    /// The brush with the best self score is picked for the whole width, and self score only
    /// measures smoothness: on some columns it has dropped below the ridge (a9-3, onto the water
    /// line) where another brush stayed on it.  A column of `chosen` more than a seed band below
    /// the seed takes the walker nearest the seed, if one is within a band of it and at least
    /// `fallenWalkerWitnesses` of `witnesses` (base method lines) are within half a band of the
    /// seed.  Without that backing the seed may be the wrong one (cloud over an aurora) and the
    /// fallen walker right, so the column stays.  Nil columns stay nil.  Unguided per-frame only.
    static func recoverFallenWalker(_ chosen: [Int?], walkers: [[Int?]], seed: [Int?],
                                    witnesses: [[Int?]], imageHeight: Int) -> [Int?] {
        let band = max(2, Int(Double(imageHeight) * seedBandFraction))
        func value(_ line: [Int?], _ x: Int) -> Int? { x < line.count ? line[x] : nil }
        return chosen.enumerated().map { x, y in
            guard let y, let s = value(seed, x), y - s > band else { return y }
            let backing = witnesses.compactMap { value($0, x) }.filter { abs($0 - s) <= band / 2 }
            guard backing.count >= fallenWalkerWitnesses else { return y }
            let inside = walkers.compactMap { value($0, x) }.filter { abs($0 - s) <= band }
            return inside.min { abs($0 - s) < abs($1 - s) } ?? y
        }
    }

    /// Flattens isolated excursions (dashes) of the per-column horizon: a column whose Y differs
    /// from the wide running median by more than ~2% of the image height is clamped to that
    /// median.  Excursions wider than half the window (real cliffs) survive, nil columns stay nil.
    static func suppressSpikes(_ horizonY: [Int?], imageWidth: Int, imageHeight: Int,
                               chainSteps: Bool = true) -> [Int?] {
        let n = horizonY.count
        guard n > 8 else { return horizonY }
        var window = max(9, imageWidth / 16)
        if window % 2 == 0 { window += 1 }
        let half = window / 2
        let tolerance = max(2, Int(Double(imageHeight) * 0.02))
        var out = horizonY
        for x in 0..<n {
            guard let y = horizonY[x] else { continue }
            let lo = max(0, x - half), hi = min(n - 1, x + half)
            var vals: [Int] = []
            vals.reserveCapacity(hi - lo + 1)
            for i in lo...hi { if let v = horizonY[i] { vals.append(v) } }
            guard vals.count >= 3 else { continue }
            vals.sort()
            let med = vals[vals.count / 2]
            if abs(y - med) > tolerance {
                out[x] = y < med ? med - tolerance : med + tolerance
            }
        }
        let bridged = bridgeFragments(out, imageWidth: imgWidthOrDefault(imageWidth), imageHeight: imageHeight)
        let repaired = repairFragmentedStretches(bridged, imageWidth: imgWidthOrDefault(imageWidth), imageHeight: imageHeight)
        let flattened = repairDetachedFlatRuns(repaired, imageWidth: imgWidthOrDefault(imageWidth),
                                               imageHeight: imageHeight, chainSteps: chainSteps)
        // Per-frame only, like the staircase rule (decision 1604).
        return chainSteps ? repairEdgeLedges(flattened, imageWidth: imgWidthOrDefault(imageWidth),
                                             imageHeight: imageHeight) : flattened
    }

    /// Edge ledges, as fractions of the image height: the smallest step that ends one, the
    /// range of heights above the line beyond it, how far that line may vary just past the
    /// step, and how far it may still be descending inward `width/20` further on.
    static let ledgeStepFraction = 0.013
    static let ledgeMinHeightFraction = 0.025
    static let ledgeMaxHeightFraction = 0.08
    static let ledgeInnerRangeFraction = 0.012
    static let ledgeInnerSlopeFraction = 0.01

    /// Repairs a ledge at either image edge: a quiet stretch (`quietRunRangeFraction`) touching
    /// the edge, `width/40` to `width/4` wide, ending in a sharp step down the frame and sitting
    /// above the line past that step (a haze edge above the real distant ground, a9-1).  The
    /// stretch is replaced by a flat continuation of the line past the step.  Taller stretches
    /// are real objects, and a line past the step that is jagged or still descending inward is
    /// no witness for what the edge should be.  Of several steps that qualify, the innermost
    /// wins.  Nil columns stay nil.
    static func repairEdgeLedges(_ line: [Int?], imageWidth: Int, imageHeight: Int) -> [Int?] {
        let n = line.count
        let span = max(8, imageWidth / 40)
        let maxWidth = imageWidth / 4
        guard n > 2 * span, maxWidth >= span else { return line }
        func rows(_ fraction: Double) -> Double { Double(imageHeight) * fraction }
        func median(_ values: ArraySlice<Int>) -> Int { values.sorted()[values.count / 2] }
        var out = line
        for mirrored in [false, true] {
            // Defined columns, counted inward from this edge.
            let columns: [(x: Int, y: Int)] = (0..<n).compactMap { d in
                let x = mirrored ? n - 1 - d : d
                return line[x].map { (x, $0) }
            }
            let ys = columns.map { $0.y }
            var found: (end: Int, y: Int)? = nil
            var lo = Int.max, hi = Int.min
            for i in ys.indices.dropFirst() {
                lo = min(lo, ys[i - 1]); hi = max(hi, ys[i - 1])
                let distance = mirrored ? n - 1 - columns[i].x : columns[i].x
                if distance > maxWidth || Double(hi - lo) > rows(quietRunRangeFraction) { break }
                guard distance >= span, Double(ys[i] - ys[i - 1]) >= rows(ledgeStepFraction) else { continue }
                let farStart = i + max(1, imageWidth / 20)
                guard farStart < ys.count else { continue }
                let near = ys[i..<min(ys.count, i + span)]
                let inner = median(near)
                let height = Double(inner - median(ys[0..<i]))
                guard height >= rows(ledgeMinHeightFraction), height <= rows(ledgeMaxHeightFraction),
                      let nearLo = near.min(), let nearHi = near.max(),
                      Double(nearHi - nearLo) <= rows(ledgeInnerRangeFraction),
                      Double(median(ys[farStart..<min(ys.count, farStart + span)]) - inner)
                        <= rows(ledgeInnerSlopeFraction)
                else { continue }
                found = (i, inner)
            }
            if let found {
                for column in columns[0..<found.end] { out[column.x] = found.y }
            }
        }
        return out
    }

    /// Fraction of the image height a flat run must sit above its surroundings to be repaired.
    static let flatRunHeightFraction = 0.04

    /// Repairs long, quiet runs that sit well above the rest of the line.  A band edge or a seed
    /// clamp leaves the line pinned on one row across open sky (aurora, a7sii, a9-3), or on a
    /// staircase of such rows (a9-1).  A candidate is either one run within 1px over `width/40`
    /// columns, or a chain of shorter 1px-flat steps (each at least `width/160`, joined by at
    /// most that many transition columns) spanning `width/40` with a total range under 2.8% of
    /// the height.  A smooth real skyline never chains like that: away from its crests its
    /// 1px plateaus are a few columns long.  Only candidates *above* the median of the nearest
    /// columns outside every candidate (up to `width/20` each side, within a third of the width)
    /// are touched, so a flat horizon level with its neighbours stays.  A flagged run is replaced
    /// by a linear continuation between the nearest defined, unflagged columns outside it (flat
    /// from one side at an image edge).  Nil columns end a run and stay nil.  With `chainSteps`
    /// false only single 1px-flat runs count (the #1616 behaviour).
    static func repairDetachedFlatRuns(_ line: [Int?], imageWidth: Int, imageHeight: Int,
                                       chainSteps: Bool = true) -> [Int?] {
        let n = line.count
        guard n > 8 else { return line }
        let minLen = max(8, imageWidth / 40)
        let stepMin = max(4, minLen / 4)
        let margin = max(2, Int(Double(imageHeight) * flatRunHeightFraction))
        let quietRange = max(2, Int(Double(imageHeight) * quietRunRangeFraction))  // chain cap, per-frame only
        let reach = max(9, imageWidth / 3)
        // The narrow reference is part of the staircase rule; without it keep the #1616 reference
        // (every trusted column within a third of the width) so the temporal guess is unchanged.
        let window = chainSteps ? max(9, imageWidth / 20) : reach
        // 1px-flat steps on the unmodified line.
        var steps: [(a: Int, b: Int, lo: Int, hi: Int)] = []
        var x = 0
        while x < n {
            guard let y0 = line[x] else { x += 1; continue }
            var lo = y0, hi = y0
            var end = x
            while end + 1 < n, let v = line[end + 1], max(hi, v) - min(lo, v) <= 1 {
                lo = min(lo, v); hi = max(hi, v); end += 1
            }
            if end - x + 1 >= stepMin { steps.append((x, end, lo, hi)) }
            x = end + 1
        }
        // Chain neighbouring steps into staircases while the total range stays quiet.
        var runs: [(a: Int, b: Int)] = []
        var k = 0
        while k < steps.count {
            let a = steps[k].a
            var b = steps[k].b, lo = steps[k].lo, hi = steps[k].hi
            var j = k + 1
            chain: while chainSteps, j < steps.count, steps[j].a - b - 1 <= stepMin {
                var nlo = min(lo, steps[j].lo), nhi = max(hi, steps[j].hi)
                for i in (b + 1)..<steps[j].a {
                    guard let v = line[i] else { break chain }
                    nlo = min(nlo, v); nhi = max(nhi, v)
                }
                guard nhi - nlo <= quietRange else { break }
                b = steps[j].b; lo = nlo; hi = nhi
                j += 1
            }
            if b - a + 1 >= minLen { runs.append((a, b)) }
            k = j
        }
        guard !runs.isEmpty else { return line }
        // Columns excluded from the reference: every candidate run at first, then (staircases
        // only) every candidate except the honest ones (see the settling pass below).
        var inRun = [Bool](repeating: false, count: n)
        for r in runs { for i in r.a...r.b { inRun[i] = true } }
        func reference(_ a: Int, _ b: Int, reach: Int, window: Int, minCount: Int = 3) -> Int? {
            var ref: [Int] = []
            var i = a - 1, got = 0
            while i >= 0, a - i <= reach, got < window {
                if !inRun[i], let v = line[i] { ref.append(v); got += 1 }
                i -= 1
            }
            i = b + 1; got = 0
            while i < n, i - b <= reach, got < window {
                if !inRun[i], let v = line[i] { ref.append(v); got += 1 }
                i += 1
            }
            guard ref.count >= minCount else { return nil }
            ref.sort()
            return ref[ref.count / 2]
        }
        var flagged = [Bool](repeating: false, count: n)
        var flaggedRuns: [(a: Int, b: Int)] = []
        var isFlagged = [Bool](repeating: false, count: runs.count)
        // A candidate that pass one measured against trusted columns and found level with them
        // (within the margin either way) is an honest stretch of the line, such as a9-1's flat 963
        // ledge just left of the high staircase.
        var honest = [Bool](repeating: false, count: runs.count)
        func test(_ idx: Int) -> Bool {
            let r = runs[idx]
            // A run covering most of the width has no trusted columns within reach: fall back to
            // the median of every column outside the runs, at any distance (one is enough; a line
            // that is flat from edge to edge has none and is never touched).
            var found = reference(r.a, r.b, reach: reach, window: window)
            if found == nil, r.b - r.a + 1 > n / 2 {
                found = reference(r.a, r.b, reach: n, window: n, minCount: 1)
            }
            guard let ref = found else { return false }
            var vals: [Int] = []
            for i in r.a...r.b { if let v = line[i] { vals.append(v) } }
            vals.sort()
            let diff = ref - vals[vals.count / 2]
            if abs(diff) <= margin { honest[idx] = true }
            return diff > margin
        }
        func flag(_ idx: Int) {
            isFlagged[idx] = true
            flaggedRuns.append(runs[idx])
            for i in runs[idx].a...runs[idx].b { flagged[i] = true }
        }
        for idx in runs.indices where test(idx) { flag(idx) }
        // Settling (staircases only): while the honest ledge is itself a candidate it hides the true
        // neighbours of the staircase, which then sees only distant, higher terrain and misses the
        // margin.  Honest candidates from pass one become references and the rest are tried again.
        // Candidates pass one could not judge (no trusted columns: a cliff whose every column is in
        // some run) or found far below their neighbours stay excluded.  Honesty is fixed after
        // pass one and flagging only grows, so this ends.
        if chainSteps, honest.contains(true) {
            let judged = honest
            for (idx, r) in runs.enumerated() where judged[idx] && !isFlagged[idx] {
                for i in r.a...r.b { inRun[i] = false }
            }
            var changed = true
            while changed {
                changed = false
                for idx in runs.indices where !isFlagged[idx] {
                    if test(idx) {
                        flag(idx)
                        for i in runs[idx].a...runs[idx].b { inRun[i] = true }
                        changed = true
                    }
                }
            }
        }
        var out = line
        for (a, b) in flaggedRuns {
            var l = a - 1
            while l >= 0, line[l] == nil || flagged[l] { l -= 1 }
            var r = b + 1
            while r < n, line[r] == nil || flagged[r] { r += 1 }
            let left = l >= 0 ? line[l] : nil
            let right = r < n ? line[r] : nil
            for i in a...b where line[i] != nil {
                if let lv = left, let rv = right {
                    let t = Double(i - l) / Double(max(1, r - l))
                    out[i] = Int((Double(lv) + t * Double(rv - lv)).rounded())
                } else if let v = left ?? right {
                    out[i] = v
                }
            }
        }
        return out
    }

    /// Total vertical range (fraction of the image height) a chain of 1px-flat steps may span
    /// and still count as one quiet run.
    static let quietRunRangeFraction = 0.028

    /// Window (as a fraction of the width) over which line breaks are counted.
    static let fragmentWindowFraction = 8
    /// Line breaks (jumps over 2% of height, or nil/defined transitions) within one window
    /// that mark a stretch as dashed, i.e. unreliable.  A real cliff is one or two breaks.
    static let fragmentBreakThreshold = 6

    /// Repairs stretches where the line is dashed on something off the median (a cloud edge):
    /// many separate breaks within a narrow window.  The stretch is replaced by a linear
    /// continuation between the nearest trusted columns outside it.  Smooth steps, isolated
    /// cliffs and isolated nil columns have too few breaks and are untouched.
    static func repairFragmentedStretches(_ line: [Int?], imageWidth: Int, imageHeight: Int) -> [Int?] {
        let n = line.count
        guard n > 8 else { return line }
        let w = max(9, imageWidth / fragmentWindowFraction)
        let tolerance = max(2, Int(Double(imageHeight) * 0.02))
        // brk[x] = 1 when there is a break between column x and x+1.
        var brk = [Int](repeating: 0, count: n)
        for x in 0..<(n - 1) {
            switch (line[x], line[x + 1]) {
            case let (a?, b?): if abs(a - b) > tolerance { brk[x] = 1 }
            case (nil, nil): break
            default: brk[x] = 1
            }
        }
        var prefix = [Int](repeating: 0, count: n + 1)
        for x in 0..<n { prefix[x + 1] = prefix[x] + brk[x] }
        var bad = [Bool](repeating: false, count: n)
        for x in 0..<n {
            let lo = max(0, x - w / 2), hi = min(n, x + w / 2 + 1)
            if prefix[hi] - prefix[lo] >= fragmentBreakThreshold { bad[x] = true }
        }
        // Extend each bad stretch to cover the dashes at its ends.
        var out = line
        var x = 0
        while x < n {
            guard bad[x] else { x += 1; continue }
            var end = x
            while end + 1 < n, bad[end + 1] { end += 1 }
            var a = x, b = end
            while a > 0, brk[a - 1] == 1 { a -= 1 }
            while b < n - 1, brk[b] == 1 { b += 1 }
            var l = a - 1
            while l >= 0, line[l] == nil { l -= 1 }
            var r = b + 1
            while r < n, line[r] == nil { r += 1 }
            let left = l >= 0 ? line[l] : nil
            let right = r < n ? line[r] : nil
            for i in a...b {
                if let lv = left, let rv = right {
                    let t = Double(i - l) / Double(max(1, r - l))
                    out[i] = Int((Double(lv) + t * Double(rv - lv)).rounded())
                } else if let v = left ?? right {
                    out[i] = v
                }
            }
            x = b + 1
        }
        return out
    }

    /// How far, as a fraction of image height, the Random Walker may move the line from the
    /// combined seed it grew out of.
    static let seedBandFraction = 0.03

    /// Fraction of columns that must lie within the band of the walker's median offset from
    /// the seed for `boundedBySeed` to follow that offset.
    static let seedShiftCoherence = 0.8

    /// Clamps the Random Walker's line to a band around the seed it grew from.  The walker
    /// refines where the seed already is; where it wanders far (a7sii at 20% of the width,
    /// onto a cloud edge 100px above a seed that was right) the seed is the better witness.
    ///
    /// The band is centred on the seed *plus the walker's median offset from it*, not on the
    /// seed itself.  The seed comes from 512px base methods and can sit off the edge by the
    /// same amount across the whole width (a ground strip in the bottom 4%: ~37 working rows
    /// high); the walker correcting that everywhere is not wandering, and must not be pulled
    /// back.  A local excursion does not move the median, so it is still clamped.  The shift
    /// is taken only when it is a coherent translation (`seedShiftCoherence` of the columns
    /// within the band of it): a walker that wanders over most of the width (a7riii aurora
    /// per-frame, onto cloud over glow) also moves the median, but not coherently, and stays
    /// bounded by the seed itself.
    /// Columns without an RW answer, or the seed, are left as they are.
    ///
    /// With `perFrame` (the unguided per-frame detection) two more rules apply:
    /// - A column where the walker climbed more than `climbedWalkerSlack` bands *above* the
    ///   band goes to `climbedWalkerLift` of the band above its centre, not to its upper edge.
    ///   A walker that far up is on a cloud or haze edge, and the upper edge left a ledge 3% of
    ///   the height above the ridge (a7riii, a9-3 per-frame).  Nearer the band it is clamped to
    ///   the edge as before, and it does not go to the centre itself: where the seed sits
    ///   below the ridge that calls ground sky.  Below the band it is always clamped to the edge.
    /// - On a long dead-flat stretch of seed (`flatSeedColumns`), a walker more than
    ///   `flatSeedOverrideBands` bands from the seed is kept as it is.  Such a stretch is a base
    ///   method's degenerate answer (DP pinned on one row), not a witness (a7sii per-frame).
    ///   A seed flat over more than half the width is a flat horizon, and keeps its authority.
    static func boundedBySeed(_ line: [Int?], seed: [Int?], imageHeight: Int,
                              perFrame: Bool = false) -> [Int?] {
        let band = max(2, Int(Double(imageHeight) * seedBandFraction))
        var offsets: [Int] = []
        for (x, y) in line.enumerated() {
            if let y, x < seed.count, let s = seed[x] { offsets.append(y - s) }
        }
        guard !offsets.isEmpty else { return line }
        offsets.sort()
        let median = offsets[offsets.count / 2]
        let coherent = offsets.filter { abs($0 - median) <= band }.count
        let shift = Double(coherent) >= seedShiftCoherence * Double(offsets.count) ? median : 0
        let flat = perFrame ? flatSeedColumns(seed) : []
        return line.enumerated().map { x, y in
            guard let y, x < seed.count, let s = seed[x] else { return y }
            if perFrame, flat[x], Double(abs(y - s)) > flatSeedOverrideBands * Double(band) { return y }
            let centre = s + shift
            if perFrame, Double(centre - band - y) > climbedWalkerSlack * Double(band) {
                return centre - Int(Double(band) * climbedWalkerLift)
            }
            return max(centre - band, min(centre + band, y))
        }
    }

    /// How far past the band's upper edge, as a fraction of the band, a per-frame walker must be
    /// before `boundedBySeed` takes it to have climbed.
    static let climbedWalkerSlack = 0.375

    /// How far above the band's centre, as a fraction of the band, `boundedBySeed` puts a
    /// per-frame walker that climbed.
    static let climbedWalkerLift = 0.25

    /// A stretch of seed within 1px over at least this fraction of the width (1/7) is taken as
    /// degenerate by `boundedBySeed`.
    static let flatSeedRunFraction = 7

    /// How many seed bands the walker must be from a degenerate seed to be believed over it.
    static let flatSeedOverrideBands = 2.5

    /// The columns of `seed` on a run within 1px at least `width/flatSeedRunFraction` long; none
    /// when such runs cover more than half the width.
    static func flatSeedColumns(_ seed: [Int?]) -> [Bool] {
        let n = seed.count
        let minLen = max(2, n / flatSeedRunFraction)
        var out = [Bool](repeating: false, count: n)
        var x = 0
        while x < n {
            guard let y0 = seed[x] else { x += 1; continue }
            var lo = y0, hi = y0, end = x
            while end + 1 < n, let v = seed[end + 1], max(hi, v) - min(lo, v) <= 1 {
                lo = min(lo, v); hi = max(hi, v); end += 1
            }
            if end - x + 1 >= minLen { for i in x...end { out[i] = true } }
            x = end + 1
        }
        // Mostly flat: that is the horizon's shape, not one method failing over a stretch.
        if out.filter({ $0 }).count > n / 2 { return [Bool](repeating: false, count: n) }
        return out
    }

    private static func imgWidthOrDefault(_ w: Int) -> Int { max(w, 1) }

    /// Replaces wide dashes the clamp pass leaves behind.  Against a much wider running median
    /// (width/6), a run of consecutive columns off by 2% of height or more and narrower than
    /// half that window is a fragment, not a real step: it is set to the median outright.
    /// "Or more" matters: the clamp pass leaves a dash at exactly median ± 2%, and a strict
    /// comparison would never bridge it.
    /// Wider runs move the median itself, so real cliffs survive; nil columns stay nil.
    static func bridgeFragments(_ line: [Int?], imageWidth: Int, imageHeight: Int) -> [Int?] {
        let narrow = bridgeRuns(line, window: imageWidth / 6,
                                tolerance: max(2, Int(Double(imageHeight) * 0.02)), maxRun: { $0 })
        // A second, coarser tier for the large dashes the first cannot see: against a median
        // a third of the width wide, a run off by 6% of height or more and under a ninth of
        // the width is a dash over a dark mountain or cloud, not ground texture (which stays
        // within the first tier's 2%).
        return bridgeRuns(narrow, window: imageWidth / 3,
                          tolerance: max(2, Int(Double(imageHeight) * 0.06)), maxRun: { $0 * 2 / 3 })
    }

    /// One tier of `bridgeFragments`: runs of columns off the running median (of `window`
    /// columns) by `tolerance` or more, and shorter than `maxRun(half window)`, are set to
    /// the median.
    static func bridgeRuns(_ line: [Int?], window rawWindow: Int, tolerance: Int,
                           maxRun maxRunFor: (Int) -> Int) -> [Int?] {
        let n = line.count
        guard n > 8 else { return line }
        var window = max(9, rawWindow)
        if window % 2 == 0 { window += 1 }
        let half = window / 2
        let maxRun = max(1, maxRunFor(half))
        var meds = [Int?](repeating: nil, count: n)
        for x in 0..<n {
            let lo = max(0, x - half), hi = min(n - 1, x + half)
            var vals: [Int] = []
            for i in lo...hi { if let v = line[i] { vals.append(v) } }
            if vals.count >= 3 { vals.sort(); meds[x] = vals[vals.count / 2] }
        }
        var out = line
        var x = 0
        while x < n {
            guard let y = line[x], let m = meds[x], abs(y - m) >= tolerance else { x += 1; continue }
            var end = x
            while end + 1 < n, let v = line[end + 1], let mm = meds[end + 1], abs(v - mm) >= tolerance { end += 1 }
            if end - x + 1 < maxRun {
                for i in x...end { if let m2 = meds[i] { out[i] = m2 } }
            }
            x = end + 1
        }
        return out
    }

    // MARK: - Base methods

    /// Run Otsu at multiple crop percentages and return per-column horizon Y at full resolution.
    ///
    /// Otsu's crop percentage has no band to be given — it decides how much of the top of the
    /// frame to throw away before thresholding — so a prior enters through the *scoring*
    /// instead: the sweep is unchanged and the crop whose result sits nearest the prior wins,
    /// rather than the one nearest the middle of the frame.  Preferring the middle is a
    /// reasonable guess with nothing else to go on and simply wrong once there is something.
    static func runOtsu(
        scaled: PixelatedImage,
        image: PixelatedImage,
        prior: Prior? = nil
    ) async -> [Int?]? {
        let cropSteps = stride(from: 10.0, through: 90.0, by: 5.0)
        var bestMask: PixelatedImage? = nil
        var bestScore = -1.0
        var bestEdge: [Bool] = []    // columns of the best crop that sit on the crop's own edge
        // The prior is in full-resolution rows; this sweep scores at the working size.
        let scaleY = Double(scaled.height) / Double(max(1, image.height))

        for crop in cropSteps {
            guard let mask = try? await scaled.horizonMask(
                at: 0,
                bottomPercentage: crop,
                useCannyEdgeDetection: false
            ) else { continue }

            let horizonY = extractHorizonY(from: mask.image)
            let defined = horizonY.compactMap { $0 }
            guard !defined.isEmpty else { continue }

            let coverage = Double(defined.count) / Double(horizonY.count)
            let score: Double
            if let prior {
                let scaledPrior = Prior(
                  yPerColumn: prior.yPerColumn.map { $0.map { Int(Double($0) * scaleY) } },
                  searchRadius: max(1, Int(Double(prior.searchRadius) * scaleY))
                )
                score = coverage * max(0.01, priorAgreement(horizonY, prior: scaledPrior))
            } else {
                let avgY = Double(defined.reduce(0, +)) / Double(defined.count)
                let heightFrac = avgY / Double(scaled.height)
                let centerPenalty = 1.0 - abs(heightFrac - 0.5) * 2.0
                score = coverage * max(0.1, centerPenalty)
            }

            if score > bestScore {
                bestScore = score
                bestMask = mask.image
                let kept = withoutCropEdge(horizonY, cropRow: Int(Double(scaled.height) * crop / 100))
                bestEdge = zip(horizonY, kept).map { $0 != nil && $1 == nil }
            }
        }

        guard let mask = bestMask else { return nil }

        // Scale to original resolution
        let origW = image.width
        let origH = image.height
        // The old tail thresholded the upscaled mask to a binary image and then read the horizon
        // from that, but a binary mask built from a column's first dark row has that same first
        // dark row, so reading it straight off the upscaled mask gives the identical answer
        // without building a full-resolution image to read. Off the cooperative pool: it is
        // full-resolution native work.
        let full = await NativeWork.run {
            fullResolutionHorizonY(of: mask, toWidth: origW, height: origH)
        }
        // The winning crop is still chosen on everything it returned; only then are the columns
        // that found no edge left unanswered, for the other methods to fill.
        return full.enumerated().map { x, y in
            bestEdge[x * bestEdge.count / full.count] ? nil : y
        }
    }

    /// `line` without the columns that sit on the first row of an Otsu crop: dark from the very
    /// top of the cropped part means the threshold found no edge there, only the crop's own.
    /// Left in, a crop at half height gives a perfectly flat mid-frame line that scores full
    /// confidence and, being centred, wins the crop sweep (a7riii aurora, a7sii per-frame).
    static func withoutCropEdge(_ line: [Int?], cropRow: Int) -> [Int?] {
        line.map { y in y.flatMap { $0 <= cropRow + 1 ? nil : $0 } }
    }

    /// How `runDP` ranks one grid candidate; the highest wins.
    ///
    /// With `edgeSupport` (the candidate's own `DPHorizonPrepared.edgeSupport`) it is
    /// coverage * support, so a line that follows an edge beats a flatter one that does not.
    /// Without it, half coverage and half smoothness, where the flattest line wins.
    static func dpCandidateScore(_ horizonY: [Int?], edgeSupport: Double?) -> Double {
        let defined = horizonY.compactMap { $0 }
        guard !defined.isEmpty else { return 0 }
        let coverage = Double(defined.count) / Double(horizonY.count)
        if let edgeSupport { return coverage * edgeSupport }
        let diffs = zip(defined.dropLast(), defined.dropFirst()).map { abs($0 - $1) }
        let smoothness = diffs.isEmpty ? 1.0 :
            1.0 / (1.0 + Double(diffs.reduce(0, +)) / Double(diffs.count))
        return coverage * 0.5 + smoothness * 0.5
    }

    /// Run DP with grid search and return per-column horizon Y at full resolution.
    /// `byEdgeSupport` picks the candidate as `dpCandidateScore` describes.
    static func runDP(
        scaled: PixelatedImage,
        image: PixelatedImage,
        params: Params,
        searchTopFraction: Double = 0.0,
        searchBottomFraction: Double = 1.0,
        byEdgeSupport: Bool = false
    ) -> [Int?]? {
        var bestMask: PixelatedImage? = nil
        var bestScore = -1.0

        // grey / Sobel / Canny do not depend on the weights below: once, not per combination
        guard let prepared = scaled.dpHorizonPrepare() else { return nil }

        for lambda in params.dpLambdas {
            for sobelW in params.dpSobelWeights {
                for cannyW in params.dpCannyWeights {
                    guard let mask = try? prepared.detect(
                        smoothnessLambda: lambda,
                        sobelWeight: sobelW,
                        cannyWeight: cannyW,
                        searchTopFraction: searchTopFraction,
                        searchBottomFraction: searchBottomFraction
                    ) else { continue }

                    let horizonY = extractHorizonY(from: mask)
                    guard horizonY.contains(where: { $0 != nil }) else { continue }

                    let score = dpCandidateScore(
                        horizonY,
                        edgeSupport: byEdgeSupport ? prepared.edgeSupport(horizonY) : nil)

                    if score > bestScore {
                        bestScore = score
                        bestMask = mask
                    }
                }
            }
        }

        guard let mask = bestMask else { return nil }

        let origW = image.width
        let origH = image.height
        return fullResolutionHorizonY(of: mask, toWidth: origW, height: origH)
    }

    /// Run standalone SIOX horizon detection and return per-column horizon Y at full resolution.
    static func runSIOX(
        scaled: PixelatedImage,
        image: PixelatedImage,
        params: Params
    ) -> [Int?] {
        let sW = scaled.width
        let sH = scaled.height
        let imgW = image.width
        let imgH = image.height

        let bandTop = Int(Double(sH) * params.sioxBandTopFraction)
        let bandBot = Int(Double(sH) * params.sioxBandBottomFraction)
        let skyFloorY = bandTop
        let groundCeilingY = bandBot

        // Ensure 8-bit for SIOX
        let img8 = scaled.mat.ensureEightBit().flatMap { PixelatedImage(mat: $0) } ?? scaled
        let pixelData: [UInt8]
        switch img8.imageData {
        case .eightBit(let buf):
            pixelData = Array(buf)
        default:
            return [Int?](repeating: nil, count: imgW)
        }
        let pixStride = img8.bytesPerRow
        let pxBpp = max(1, img8.bytesPerPixel)
        let halfW = 30
        let intensityWeight: Float = 100.0

        // sRGB -> linear LUT
        let linearLUT: [Float] = (0..<256).map { v in
            let n = Float(v) / 255.0
            return n <= 0.04045 ? n / 12.92 : pow((n + 0.055) / 1.055, 2.4)
        }

        func linRGBtoLABI(r: Float, g: Float, b: Float)
            -> (L: Float, a: Float, b: Float, I: Float)
        {
            let X = 0.4124564*r + 0.3575761*g + 0.1804375*b
            let Y = 0.2126729*r + 0.7151522*g + 0.0721750*b
            let Z = 0.0193339*r + 0.1191920*g + 0.9503041*b
            let Xn: Float = 0.95047, Yn: Float = 1.0, Zn: Float = 1.08883
            func f(_ t: Float) -> Float {
                t > 0.008856 ? pow(t, 1.0/3.0) : 7.787*t + (16.0/116.0)
            }
            let (fx, fy, fz) = (f(X/Xn), f(Y/Yn), f(Z/Zn))
            return (116.0*fy - 16.0, 500.0*(fx - fy), 200.0*(fy - fz), Y)
        }

        func dist2(_ l1: Float, _ a1: Float, _ b1: Float, _ i1: Float,
                   _ l2: Float, _ a2: Float, _ b2: Float, _ i2: Float) -> Float {
            let dL = l1-l2, da = a1-a2, db = b1-b2, di = i1-i2
            return dL*dL + da*da + db*db + di*di
        }

        // Windowed LAB cache with prefix sums
        let globalTop = max(0, bandTop - 20)
        let globalBot = min(sH - 1, bandBot + 20)
        let rowStep = 2
        let bandH = (globalBot - globalTop) / rowStep + 1
        let pxLeft = max(0, 0 - halfW)
        let pxRight = min(sW - 1, sW - 1 + halfW)
        let pxWidth = pxRight - pxLeft + 1

        var winL  = [Float](repeating: 0, count: bandH * sW)
        var winA  = [Float](repeating: 0, count: bandH * sW)
        var winBB = [Float](repeating: 0, count: bandH * sW)
        var winI  = [Float](repeating: 0, count: bandH * sW)

        for iy in stride(from: globalTop, through: globalBot, by: rowStep) {
            let ri = (iy - globalTop) / rowStep
            var prefR = [Float](repeating: 0, count: pxWidth + 1)
            var prefG = [Float](repeating: 0, count: pxWidth + 1)
            var prefB = [Float](repeating: 0, count: pxWidth + 1)
            for i in 0..<pxWidth {
                let ix = pxLeft + i
                let base = iy * pixStride + ix * pxBpp
                guard base + 2 < pixelData.count, base >= 0 else { continue }
                let bV = linearLUT[Int(pixelData[base])]
                let gV = pxBpp > 1 ? linearLUT[Int(pixelData[base + 1])] : bV
                let rV = pxBpp > 2 ? linearLUT[Int(pixelData[base + 2])] : bV
                prefR[i+1] = prefR[i] + rV
                prefG[i+1] = prefG[i] + gV
                prefB[i+1] = prefB[i] + bV
            }
            for ix in 0..<sW {
                let i = ix - pxLeft
                let lo = max(0, i - halfW)
                let hi = min(pxWidth - 1, i + halfW)
                let cnt = Float(hi - lo + 1)
                let mr = (prefR[hi+1] - prefR[lo]) / cnt
                let mg = (prefG[hi+1] - prefG[lo]) / cnt
                let mb = (prefB[hi+1] - prefB[lo]) / cnt
                let (L, a, lab_b, intensity) = linRGBtoLABI(r: mr, g: mg, b: mb)
                let idx = ri * sW + ix
                winL[idx] = L; winA[idx] = a; winBB[idx] = lab_b
                winI[idx] = intensity * intensityWeight
            }
        }

        func labiAt(ix: Int, iy: Int) -> (L: Float, a: Float, b: Float, I: Float) {
            let ri = min((iy - globalTop) / rowStep, bandH - 1)
            let idx = ri * sW + ix
            return (winL[idx], winA[idx], winBB[idx], winI[idx])
        }

        // Global centroids
        let centroidColStep = max(1, sW / 40)
        var skyLSum: Float = 0, skyASum: Float = 0, skyBBSum: Float = 0, skyISum: Float = 0
        var nSky = 0
        for ix in stride(from: 0, through: sW - 1, by: centroidColStep) {
            let yStep = max(1, skyFloorY / 20)
            for iy in stride(from: 0, to: skyFloorY, by: yStep) {
                let base = iy * pixStride + ix * pxBpp
                guard base + 2 < pixelData.count, base >= 0 else { continue }
                let bV = linearLUT[Int(pixelData[base])]
                let gV = pxBpp > 1 ? linearLUT[Int(pixelData[base + 1])] : bV
                let rV = pxBpp > 2 ? linearLUT[Int(pixelData[base + 2])] : bV
                let (L, a, b, rawI) = linRGBtoLABI(r: rV, g: gV, b: bV)
                skyLSum += L; skyASum += a; skyBBSum += b
                skyISum += rawI * intensityWeight
                nSky += 1
            }
        }
        let nSkyF = Float(max(1, nSky))
        let gSkyL = skyLSum / nSkyF, gSkyA = skyASum / nSkyF
        let gSkyBB = skyBBSum / nSkyF, gSkyI = skyISum / nSkyF

        var gndLSum: Float = 0, gndASum: Float = 0, gndBBSum: Float = 0, gndISum: Float = 0
        var nGnd = 0
        for ix in stride(from: 0, through: sW - 1, by: centroidColStep) {
            let rowSpan = sH - groundCeilingY
            let yStep = max(1, rowSpan / 20)
            for iy in stride(from: groundCeilingY, to: sH, by: yStep) {
                let base = iy * pixStride + ix * pxBpp
                guard base + 2 < pixelData.count, base >= 0 else { continue }
                let bV = linearLUT[Int(pixelData[base])]
                let gV = pxBpp > 1 ? linearLUT[Int(pixelData[base + 1])] : bV
                let rV = pxBpp > 2 ? linearLUT[Int(pixelData[base + 2])] : bV
                let (L, a, b, rawI) = linRGBtoLABI(r: rV, g: gV, b: bV)
                gndLSum += L; gndASum += a; gndBBSum += b
                gndISum += rawI * intensityWeight
                nGnd += 1
            }
        }
        let nGndF = Float(max(1, nGnd))
        let gGndL = gndLSum / nGndF, gGndA = gndASum / nGndF
        let gGndBB = gndBBSum / nGndF, gGndI = gndISum / nGndF

        // Per-column scan
        let minConsecutive = 4
        var scaledResult = [Int?](repeating: nil, count: sW)
        for ix in 0..<sW {
            var consecutiveTerrain = 0
            var horizonY = groundCeilingY
            for iy in skyFloorY..<groundCeilingY {
                let (L, a, b, I) = labiAt(ix: ix, iy: iy)
                if dist2(L, a, b, I, gGndL, gGndA, gGndBB, gGndI) <
                   dist2(L, a, b, I, gSkyL, gSkyA, gSkyBB, gSkyI) {
                    consecutiveTerrain += 1
                    if consecutiveTerrain >= minConsecutive {
                        horizonY = iy - minConsecutive + 1
                        break
                    }
                } else {
                    consecutiveTerrain = 0
                }
            }

            // Gradient-aware correction: search upward from the color-based
            // horizon for a strong vertical L* gradient within 30 rows.
            // This pulls the horizon back up to the true ridgeline when
            // bright snow/canopy was classified as sky by the color scan.
            let gradSearchUp = min(30, horizonY - skyFloorY)
            if gradSearchUp > 2 {
                var bestGradY = horizonY
                var bestGrad: Float = 0
                for checkY in (horizonY - gradSearchUp)..<horizonY {
                    let iy0 = max(globalTop, checkY - 1)
                    let iy1 = min(globalBot, checkY + 1)
                    let (L0, _, _, _) = labiAt(ix: ix, iy: iy0)
                    let (L1, _, _, _) = labiAt(ix: ix, iy: iy1)
                    let grad = abs(L1 - L0)
                    if grad > bestGrad {
                        bestGrad = grad
                        bestGradY = checkY
                    }
                }
                // Only snap if there's a meaningful gradient (>5 L* units)
                if bestGrad > 5.0 {
                    horizonY = bestGradY
                }
            }

            scaledResult[ix] = max(skyFloorY, min(horizonY, groundCeilingY))
        }

        // Median filter
        let medW = 40
        var smoothed = scaledResult
        for ix in 0..<sW {
            guard scaledResult[ix] != nil else { continue }
            let lo = max(0, ix - medW)
            let hi = min(sW - 1, ix + medW)
            var window: [Int] = []
            for jx in lo...hi { if let y = scaledResult[jx] { window.append(y) } }
            if !window.isEmpty {
                window.sort()
                smoothed[ix] = window[window.count / 2]
            }
        }

        // Scale back to original resolution
        return scaleHorizonY(smoothed, fromWidth: sW, toWidth: imgW,
                             scaleY: Double(sH) / Double(imgH))
    }

    // MARK: - Vertical Gradient Profile

    /// Run vertical gradient profile horizon detection.
    /// For each column, finds the strongest sustained vertical gradient transition
    /// in a smoothed brightness profile — the sky→ground boundary.
    /// Complementary to color-based methods because it relies purely on edge structure.
    static func runGradProfile(
        scaled: PixelatedImage,
        image: PixelatedImage,
        searchTopFraction: Double = 0.05,
        searchBottomFraction: Double = 0.95,
        verticalSmoothRadius: Int = 5,
        columnSmoothRadius: Int = 20
    ) -> [Int?] {
        let sW = scaled.width
        let sH = scaled.height
        let imgW = image.width
        let imgH = image.height

        let searchTop = max(0, Int(Double(sH) * searchTopFraction))
        let searchBot = min(sH - 1, Int(Double(sH) * searchBottomFraction))

        // Ensure 8-bit for gradient computation
        let img8 = scaled.mat.ensureEightBit().flatMap { PixelatedImage(mat: $0) } ?? scaled
        let pixelData: [UInt8]
        let cpp: Int
        switch img8.imageData {
        case .eightBit(let buf):
            pixelData = Array(buf)
            cpp = img8.componentsPerPixel
        default:
            return [Int?](repeating: nil, count: imgW)
        }
        let pixStride = img8.bytesPerRow

        var horizonYScaled = [Int?](repeating: nil, count: sW)

        for x in 0..<sW {
            // Extract column brightness (average of channels)
            var colBrightness = [Float](repeating: 0, count: sH)
            for y in 0..<sH {
                let base = y * pixStride + x * cpp
                if cpp >= 3 && base + 2 < pixelData.count {
                    colBrightness[y] = (Float(pixelData[base]) + Float(pixelData[base+1]) + Float(pixelData[base+2])) / 3.0
                } else if base < pixelData.count {
                    colBrightness[y] = Float(pixelData[base])
                }
            }

            // Smooth column brightness to suppress noise/stars
            let smoothR = verticalSmoothRadius
            var smoothBright = [Float](repeating: 0, count: sH)
            for y in 0..<sH {
                let lo = max(0, y - smoothR)
                let hi = min(sH - 1, y + smoothR)
                var sum: Float = 0
                for j in lo...hi { sum += colBrightness[j] }
                smoothBright[y] = sum / Float(hi - lo + 1)
            }

            // Absolute vertical gradient
            var gradProfile = [Float](repeating: 0, count: sH)
            for y in 1..<(sH - 1) {
                gradProfile[y] = abs(smoothBright[y + 1] - smoothBright[y - 1]) / 2.0
            }

            // Smooth gradient profile to find sustained transitions
            let gradSmoothR = smoothR * 2
            var smoothGrad = [Float](repeating: 0, count: sH)
            for y in searchTop...searchBot {
                let lo = max(searchTop, y - gradSmoothR)
                let hi = min(searchBot, y + gradSmoothR)
                var sum: Float = 0
                for j in lo...hi { sum += gradProfile[j] }
                smoothGrad[y] = sum / Float(hi - lo + 1)
            }

            // Find peak gradient in search band
            var bestY = (searchTop + searchBot) / 2
            var bestGrad: Float = 0
            for y in searchTop...searchBot {
                if smoothGrad[y] > bestGrad {
                    bestGrad = smoothGrad[y]
                    bestY = y
                }
            }

            // Refine to exact peak within ±smoothR
            var refinedY = bestY
            var refinedGrad: Float = 0
            let refLo = max(searchTop, bestY - smoothR)
            let refHi = min(searchBot, bestY + smoothR)
            for y in refLo...refHi {
                if gradProfile[y] > refinedGrad {
                    refinedGrad = gradProfile[y]
                    refinedY = y
                }
            }

            // Only accept if gradient is meaningful
            if bestGrad >= 2.0 {
                horizonYScaled[x] = refinedY
            }
        }

        // Column-wise median filter
        let medW = columnSmoothRadius
        var smoothed = horizonYScaled
        for x in 0..<sW {
            guard horizonYScaled[x] != nil else { continue }
            let lo = max(0, x - medW)
            let hi = min(sW - 1, x + medW)
            var window: [Int] = []
            for jx in lo...hi {
                if let y = horizonYScaled[jx] { window.append(y) }
            }
            if !window.isEmpty {
                window.sort()
                smoothed[x] = window[window.count / 2]
            }
        }

        // Scale back to original resolution
        return scaleHorizonY(smoothed, fromWidth: sW, toWidth: imgW,
                             scaleY: Double(sH) / Double(imgH))
    }

    // MARK: - Texture/Entropy

    /// Run texture-based horizon detection via local variance transition.
    /// Sky has low texture variance; ground has high variance. The horizon is
    /// where variance transitions from low to high.
    static func runTexture(
        scaled: PixelatedImage,
        image: PixelatedImage,
        searchTopFraction: Double = 0.05,
        searchBottomFraction: Double = 0.95,
        windowRadius: Int = 8,
        columnSmoothRadius: Int = 20
    ) -> [Int?] {
        let sW = scaled.width
        let sH = scaled.height
        let imgW = image.width
        let imgH = image.height

        let searchTop = max(0, Int(Double(sH) * searchTopFraction))
        let searchBot = min(sH - 1, Int(Double(sH) * searchBottomFraction))

        // The derivative below reads `derivR` rows either side of every row it scores, so the
        // band needs 2 * derivR + 1 rows or its range is inverted, which traps.  A band that
        // narrow has no variance transition to find: report no horizon from this method.
        let derivR = 3
        guard searchBot - searchTop >= 2 * derivR else {
            return [Int?](repeating: nil, count: imgW)
        }

        let img8 = scaled.mat.ensureEightBit().flatMap { PixelatedImage(mat: $0) } ?? scaled
        let pixelData: [UInt8]
        let cpp: Int
        switch img8.imageData {
        case .eightBit(let buf):
            pixelData = Array(buf)
            cpp = img8.componentsPerPixel
        default:
            return [Int?](repeating: nil, count: imgW)
        }
        let pixStride = img8.bytesPerRow
        let winR = windowRadius

        var horizonYScaled = [Int?](repeating: nil, count: sW)

        for x in 0..<sW {
            // Extract column brightness
            var colBright = [Float](repeating: 0, count: sH)
            for y in 0..<sH {
                let base = y * pixStride + x * cpp
                if cpp >= 3 && base + 2 < pixelData.count {
                    colBright[y] = (Float(pixelData[base]) + Float(pixelData[base+1]) + Float(pixelData[base+2])) / 3.0
                } else if base < pixelData.count {
                    colBright[y] = Float(pixelData[base])
                }
            }

            // Local variance via prefix sums
            var prefSum = [Float](repeating: 0, count: sH + 1)
            var prefSqSum = [Float](repeating: 0, count: sH + 1)
            for y in 0..<sH {
                prefSum[y + 1] = prefSum[y] + colBright[y]
                prefSqSum[y + 1] = prefSqSum[y] + colBright[y] * colBright[y]
            }

            var localVar = [Float](repeating: 0, count: sH)
            for y in searchTop...searchBot {
                let lo = max(0, y - winR)
                let hi = min(sH - 1, y + winR)
                let n = Float(hi - lo + 1)
                let mean = (prefSum[hi + 1] - prefSum[lo]) / n
                let meanSq = (prefSqSum[hi + 1] - prefSqSum[lo]) / n
                localVar[y] = max(0, meanSq - mean * mean)
            }

            // Smooth variance profile
            var smoothVar = [Float](repeating: 0, count: sH)
            for y in searchTop...searchBot {
                let lo = max(searchTop, y - winR)
                let hi = min(searchBot, y + winR)
                var sum: Float = 0
                for j in lo...hi { sum += localVar[j] }
                smoothVar[y] = sum / Float(hi - lo + 1)
            }

            // Derivative of variance: find max increase (low→high transition)
            var varDeriv = [Float](repeating: 0, count: sH)
            for y in (searchTop + derivR)...(searchBot - derivR) {
                varDeriv[y] = smoothVar[y + derivR] - smoothVar[y - derivR]
            }

            // Smooth derivative
            var smoothDeriv = [Float](repeating: 0, count: sH)
            let derivSmoothR = 4
            for y in searchTop...searchBot {
                let lo = max(searchTop, y - derivSmoothR)
                let hi = min(searchBot, y + derivSmoothR)
                var sum: Float = 0
                for j in lo...hi { sum += varDeriv[j] }
                smoothDeriv[y] = sum / Float(hi - lo + 1)
            }

            // Peak positive derivative = horizon
            var bestY = (searchTop + searchBot) / 2
            var bestDeriv: Float = 0
            for y in searchTop...searchBot {
                if smoothDeriv[y] > bestDeriv {
                    bestDeriv = smoothDeriv[y]
                    bestY = y
                }
            }

            if bestDeriv > 5.0 {
                horizonYScaled[x] = bestY
            }
        }

        // Column-wise median filter
        let medW = columnSmoothRadius
        var smoothed = horizonYScaled
        for x in 0..<sW {
            guard horizonYScaled[x] != nil else { continue }
            let lo = max(0, x - medW)
            let hi = min(sW - 1, x + medW)
            var window: [Int] = []
            for jx in lo...hi {
                if let y = horizonYScaled[jx] { window.append(y) }
            }
            if !window.isEmpty {
                window.sort()
                smoothed[x] = window[window.count / 2]
            }
        }

        return scaleHorizonY(smoothed, fromWidth: sW, toWidth: imgW,
                             scaleY: Double(sH) / Double(imgH))
    }

    // MARK: - Random Walker refinement

    /// Run Random Walker refinement with a simulated painted band.
    private static func runRandomWalker(
        image: PixelatedImage,
        baseHorizonY: [Int?],
        brushRadius: Int,
        beta: Double,
        maxWorkingWidth: Int32
    ) -> [Int?] {
        let imgW = image.width
        let imgH = image.height

        var bandTop = [Int32](repeating: -1, count: imgW)
        var bandBot = [Int32](repeating: -1, count: imgW)
        var skyFloor = [Int32](repeating: -1, count: imgW)
        var groundCeil = [Int32](repeating: -1, count: imgW)

        for x in 0..<imgW {
            guard let y = baseHorizonY[x] else { continue }
            let top = max(0, y - brushRadius)
            let bot = min(imgH - 1, y + brushRadius)
            bandTop[x] = Int32(top)
            bandBot[x] = Int32(bot)
            skyFloor[x] = Int32(max(0, top))
            groundCeil[x] = Int32(min(imgH - 1, bot))
        }

        let resultY = PixelatedImageBridge.randomWalkerHorizon(
            image.mat,
            bandTopY: bandTop,
            bandBottomY: bandBot,
            skyFloorY: skyFloor,
            groundCeilY: groundCeil,
            beta: beta,
            maxWorkingWidth: maxWorkingWidth
        )

        // What `extractHorizonY` reads back from the binary mask built from these: a row in
        // [0, H) is itself, and anything else (all sky, or at/below the last row) is no horizon.
        return resultY.map { $0 >= 0 && Int($0) < imgH ? Int($0) : nil }
    }

    // MARK: - Helpers

    /// The fraction of a base method's defined columns that land within the prior's search
    /// radius.  Zero when it has no defined columns at all.
    ///
    /// A fraction rather than a pass/fail, because a method is usually right over most of the
    /// frame and lost over one stretch of it — that is worth keeping at reduced weight, and
    /// `confidenceWeightedCombine`'s per-column median filtering handles the lost stretch.
    static func priorAgreement(_ horizonY: [Int?], prior: Prior) -> Double {
        var within = 0, total = 0
        for x in 0..<min(horizonY.count, prior.yPerColumn.count) {
            guard let y = horizonY[x], let expected = prior.yPerColumn[x] else { continue }
            total += 1
            if abs(y - expected) <= prior.searchRadius { within += 1 }
        }
        guard total > 0 else { return 0 }
        return Double(within) / Double(total)
    }

    /// `horizonY` confined to the prior's band, with columns it left undefined taken from the
    /// prior outright.
    static func boundedByPrior(_ horizonY: [Int?], prior: Prior) -> [Int?] {
        var result = horizonY
        var boundedCount = 0
        var filledCount = 0
        for x in 0..<min(result.count, prior.yPerColumn.count) {
            guard let expected = prior.yPerColumn[x] else { continue }
            guard let y = result[x] else {
                result[x] = expected
                filledCount += 1
                continue
            }
            let bounded = max(expected - prior.searchRadius,
                              min(expected + prior.searchRadius, y))
            if bounded != y { boundedCount += 1 }
            result[x] = bounded
        }
        if boundedCount > 0 || filledCount > 0 {
            Log.i("CombinedHorizonDetector: prior bounded \(boundedCount) columns and filled "
                    + "\(filledCount) before Random Walker seeding")
        }
        return result
    }

    /// Compute a confidence score for a horizon Y array:
    /// coverage × smoothness × continuity × plausibility.
    /// Returns a value in [0, 1] where higher = more confident.
    ///
    /// ## Why continuity is separate from smoothness
    ///
    /// `smoothness` is a function of the *mean* absolute column-to-column difference, so it is
    /// dominated by the bulk of the curve and cannot see a small number of catastrophic jumps.
    /// Measured on `LRT_08_15_2026-a9-1-aurora` frame 1310 (6000x4000), Otsu returns a curve that
    /// sits at row 1208 across both edges of the frame and at row 3420 in the middle — it teleports
    /// **52% of the frame height** twice — and its mean difference is 0.9 px, for a smoothness of
    /// 0.955.  A perfectly flat line scores 0.999.  A horizon that jumps half the frame in one
    /// column is not a horizon, and the mean is the wrong statistic to notice it with.
    ///
    /// `continuity` looks at the largest single-column jump instead, which separates the two cases
    /// cleanly on every frame measured: on the ground-truth fixtures the truth curve and all five
    /// base methods are under 2.5% of height, while the failing detections on the a9 sequence run
    /// 16-79%.
    ///
    /// ## Why plausibility no longer prefers the centre of the frame
    ///
    /// It used to be a stepped ramp peaking at mid-frame: a flat 0.3 outside 15-85% of height, 0
    /// outside 5-95%, and `1 - |frac - 0.5| * 1.2` in between.  Two things were wrong with it.
    ///
    /// The steps put a **2x discontinuity at exactly 85% of height**, and this app's horizons live
    /// right there.  The ground truth of the two fixture sequences sits at 82.1% and 75.2%; DP's
    /// (correct) answer on the a9 sequence sits at 85.1-87.8% on every frame measured, i.e. always
    /// just over the cliff.  It scored 0.2993-0.2999 on all of them — the lowest of the five — while
    /// Otsu and SIOX, wrong by up to 2200 px at the frame edges, scored 0.84-0.95.  A 4-pixel move
    /// of a 4000-row frame's horizon halved the weight of the only method that was right.
    ///
    /// The centre preference was also simply false for the domain.  Nighttime timelapse is shot
    /// with the camera aimed up; the horizon belongs low in the frame.  Nothing measured here has
    /// its true horizon near the middle, so a prior that rewards the middle rewards being wrong.
    ///
    /// What survives is the part that was doing real work: a "horizon" jammed against the top or
    /// bottom edge of the frame means the method found the frame boundary, not a skyline.  That is
    /// now the whole term, and it is continuous.
    static func horizonConfidence(_ horizonY: [Int?], imageHeight: Int) -> Double {
        let defined = horizonY.compactMap { $0 }
        guard defined.count > horizonY.count / 20 else { return 0 }

        // Coverage: fraction of columns with a defined horizon
        let coverage = Double(defined.count) / Double(max(1, horizonY.count))

        // Smoothness: 1 / (1 + mean absolute column-to-column diff / imageHeight)
        // Normalized by image height so it's scale-invariant.
        let diffs = zip(defined.dropLast(), defined.dropFirst()).map { abs($0 - $1) }
        let meanDiff = diffs.isEmpty ? 0.0 : Double(diffs.reduce(0, +)) / Double(diffs.count)
        let normalizedDiff = meanDiff / Double(max(1, imageHeight))
        // A meanDiff of ~0.5% of height = very smooth, ~5% = quite rough
        let smoothness = 1.0 / (1.0 + normalizedDiff * 200.0)

        // Continuity: the largest single-column jump, as a fraction of image height.
        // Free below `jumpTolerance` — a real skyline has cliff edges — and falling away
        // steeply above it.  At a 20% jump the factor is 0.12; at 50% it is 0.05.
        let maxJump = Double(diffs.max() ?? 0) / Double(max(1, imageHeight))
        let continuity = 1.0 / (1.0 + max(0.0, maxJump - jumpTolerance) * jumpFalloff)

        // Plausibility: a horizon pressed against the top or bottom edge of the frame is the
        // frame boundary, not a skyline.  No preference between the rest — see above.
        let avg = Double(defined.reduce(0, +)) / Double(defined.count)
        let heightFrac = avg / Double(imageHeight)
        let edgeDistance = min(heightFrac, 1.0 - heightFrac)     // 0 at an edge, 0.5 at centre
        let plausibility = (edgeDistance - edgeRejectFloor) / (edgeRejectCeiling - edgeRejectFloor)
        let clampedPlausibility = max(0.05, min(1.0, plausibility))

        return coverage * smoothness * continuity * clampedPlausibility
    }

    /// True when the mean defined row lies within `edgeRejectFloor` of the top or bottom edge.
    static func isEdgeJammed(_ horizonY: [Int?], imageHeight: Int) -> Bool {
        let defined = horizonY.compactMap { $0 }
        guard !defined.isEmpty else { return true }
        let avg = Double(defined.reduce(0, +)) / Double(defined.count)
        let frac = avg / Double(max(1, imageHeight))
        return min(frac, 1.0 - frac) < edgeRejectFloor
    }

    /// True when the mean defined row lies within `bandTopMargin` of the top of the search band
    /// (or above it): the method returned the band edge rather than a skyline.  Only the top is
    /// guarded; the band bottom is deliberately low for a9's low horizons.
    static func isBandTopJammed(_ horizonY: [Int?], imageHeight: Int,
                                searchTopFraction: Double) -> Bool {
        let defined = horizonY.compactMap { $0 }
        guard !defined.isEmpty else { return false }
        let avg = Double(defined.reduce(0, +)) / Double(defined.count)
        let frac = avg / Double(max(1, imageHeight))
        return frac < searchTopFraction + bandTopMargin
    }

    /// How far below the search band top (fraction of height) still counts as jammed there.
    static let bandTopMargin = 0.02

    /// Largest single-column jump, as a fraction of image height, that `continuity` does not
    /// penalise at all.  The ground-truth horizons measured here peak at 0.08%, and the widest
    /// jump any base method makes on them is 2.3%.
    static let jumpTolerance = 0.02

    /// How steeply `continuity` falls away past `jumpTolerance`.
    static let jumpFalloff = 40.0

    /// Below this distance from the nearest frame edge (as a fraction of height) the answer is
    /// treated as a failed detection and scored to zero.
    static let edgeRejectFloor = 0.02

    /// At or beyond this distance from the nearest frame edge the answer is fully plausible.
    static let edgeRejectCeiling = 0.08

    /// Compute per-column local smoothness weights for a horizon Y array.
    /// Each column gets a weight in (0, 1] based on how stable (non-spiky) the
    /// detector is in a local window around that column. A detector that makes a
    /// sudden jump at column X gets a low weight at X regardless of its global score.
    static func perColumnLocalWeights(
        _ horizonY: [Int?],
        imageHeight: Int,
        windowHalf: Int = 20
    ) -> [Double] {
        let n = horizonY.count
        let scale = Double(max(1, imageHeight))
        var weights = [Double](repeating: 0.0, count: n)
        for x in 0..<n {
            guard horizonY[x] != nil else { continue }
            let lo = max(0, x - windowHalf)
            let hi = min(n - 1, x + windowHalf)
            var window: [Int] = []
            for j in lo...hi { if let y = horizonY[j] { window.append(y) } }
            guard window.count >= 3 else { weights[x] = 0.5; continue }
            let mean = Double(window.reduce(0, +)) / Double(window.count)
            let mad = window.map { abs(Double($0) - mean) }.reduce(0.0, +) / Double(window.count)
            // Normalize by image height so scale-invariant.
            // mad ≈ 0 → weight 1.0; mad ≈ 1% height → weight ~0.67; mad ≈ 5% height → weight ~0.17
            weights[x] = 1.0 / (1.0 + (mad / scale) * 50.0)
        }
        return weights
    }

    /// Median-filter a sparse [Int?] horizon array to remove residual spike columns.
    static func medianFilterHorizonY(_ horizonY: [Int?], windowHalf: Int) -> [Int?] {
        let n = horizonY.count
        var result = horizonY
        for x in 0..<n {
            guard horizonY[x] != nil else { continue }
            let lo = max(0, x - windowHalf)
            let hi = min(n - 1, x + windowHalf)
            var window: [Int] = []
            for j in lo...hi { if let y = horizonY[j] { window.append(y) } }
            if !window.isEmpty {
                window.sort()
                result[x] = window[window.count / 2]
            }
        }
        return result
    }

    /// The value the outlier filter measures "far away" from, for one column.
    ///
    /// The obvious choice is the plain median, and that is what this was.  It assumes the methods
    /// mostly agree and that at most a minority has slipped — true when they are all looking at the
    /// same edge, false when they disagree about *which* edge is the horizon.  In that case the
    /// median is just whichever answer happens to sort into the middle, and the filter then throws
    /// away everything else, so a lone accurate method loses to a caucus of inaccurate ones no
    /// matter how much confidence it carries.  Measured on `LRT_08_15_2026-a9-1-aurora` frame 1310,
    /// column 0: SIOX says row 598, Otsu 1208, texture 1513, DP 3367, and the truth is 3390.  The
    /// median picks 1513 and DP — the only one that is right, and by then the heaviest-weighted —
    /// is dropped as the outlier.
    ///
    /// So split the entries wherever consecutive values are more than `threshold` apart, and take
    /// the median of the heaviest resulting group: when the methods agree there is exactly one
    /// group and this is the plain median of all the entries, bit for bit; when they split,
    /// confidence decides which group the column is drawn from rather than the accident of sort
    /// order.
    ///
    /// Returns 0 for no entries; the caller only reaches this with two or more.
    static func outlierReference(_ entries: [(y: Int, weight: Double)], threshold: Int) -> Int {
        guard !entries.isEmpty else { return 0 }
        let sorted = entries.sorted { $0.y < $1.y }
        var clusters: [[(y: Int, weight: Double)]] = []
        for entry in sorted {
            if let last = clusters.last?.last, entry.y - last.y <= threshold {
                clusters[clusters.count - 1].append(entry)
            } else {
                clusters.append([entry])
            }
        }
        let heaviest = clusters.max { a, b in
            a.reduce(0.0) { $0 + $1.weight } < b.reduce(0.0) { $0 + $1.weight }
        } ?? sorted
        return heaviest[heaviest.count / 2].y
    }

    /// Confidence-weighted combine: merge multiple horizon Y arrays, weighting
    /// each method's contribution by its global confidence × per-column local
    /// smoothness. This prevents a noisy detector from raising the noise floor at
    /// columns where it makes a sudden spike, even if it's globally smooth.
    static func confidenceWeightedCombine(
        _ methodsAndWeights: [([Int?], Double)],
        outlierThreshold: Int,
        imageHeight: Int
    ) -> [Int?] {
        guard let (first, _) = methodsAndWeights.first else { return [] }
        let w = first.count

        // Precompute per-column local smoothness for each detector
        let localWeightsPerMethod: [[Double]] = methodsAndWeights.map { (arr, _) in
            perColumnLocalWeights(arr, imageHeight: imageHeight)
        }

        var result = [Int?](repeating: nil, count: w)

        for x in 0..<w {
            // Collect (value, effective-weight) pairs — effective weight = globalConf × localSmooth
            var entries: [(y: Int, weight: Double)] = []
            for (idx, (arr, conf)) in methodsAndWeights.enumerated() {
                if x < arr.count, let y = arr[x] {
                    let localW = x < localWeightsPerMethod[idx].count ? localWeightsPerMethod[idx][x] : 1.0
                    entries.append((y, conf * localW))
                }
            }
            guard !entries.isEmpty else { continue }

            if entries.count == 1 {
                result[x] = entries[0].y
                continue
            }

            // Pick the reference point the outlier filter measures against.
            let med = outlierReference(entries, threshold: outlierThreshold)

            // Filter outliers
            let filtered = entries.filter { abs($0.y - med) <= outlierThreshold }

            if filtered.isEmpty {
                result[x] = med
                continue
            }

            // Weighted average of non-outlier values
            let totalWeight = filtered.reduce(0.0) { $0 + $1.weight }
            if totalWeight > 1e-10 {
                let weightedSum = filtered.reduce(0.0) { $0 + Double($1.y) * $1.weight }
                result[x] = Int((weightedSum / totalWeight).rounded())
            } else {
                result[x] = filtered[filtered.count / 2].y
            }
        }

        // Final median-filter pass to remove any residual spike columns before RW refinement.
        return medianFilterHorizonY(result, windowHalf: 12)
    }

    /// Extract per-column horizon Y (topmost ground pixel) from a mask.
    /// Per-column horizon of `mask` at the full image size: upscale when the working mask is
    /// smaller, then read the first dark row of each column. Unscaled masks are read as they are.
    static func fullResolutionHorizonY(of mask: PixelatedImage, toWidth width: Int, height: Int) -> [Int?] {
        if mask.width != width || mask.height != height,
           let up = mask.mat.upScale(to: UInt(width), height: UInt(height)),
           let upscaled = PixelatedImage(mat: up) {
            return extractHorizonY(from: upscaled)
        }
        return extractHorizonY(from: mask)
    }

    static func extractHorizonY(from mask: PixelatedImage) -> [Int?] {
        let w = mask.width
        let h = mask.height
        var result = [Int?](repeating: nil, count: w)
        // Use mat.dataPtr + bytesPerRow stride so row-padding in the cv::Mat
        // (where mat.step > width × channels) is handled correctly.
        // The UnsafeBufferPointer from imageData has count = w*h*cpp (no padding),
        // which would trap on stride-based offsets, so we go through the raw pointer.
        guard let rawPtr = mask.mat.dataPtr else { return result }
        let cpp = mask.componentsPerPixel
        let rowBytes = mask.bytesPerRow   // == mat.step, includes any padding
        let totalBytes = h * rowBytes
        switch mask.imageData {
        case .eightBit:
            let ptr = rawPtr.assumingMemoryBound(to: UInt8.self)
            // Row by row: the first row at or below the threshold in each column. Walking a
            // full-resolution mask column by column strides a whole row per step and misses the
            // cache on every read; this reads memory in order and stops once every column has
            // an answer. The answer for each column is the same.
            var remaining = w
            for y in 0..<h where remaining > 0 {
                for x in 0..<w where result[x] == nil {
                    let offset = y * rowBytes + x * cpp
                    if offset < totalBytes && ptr[offset] <= 127 {
                        result[x] = y
                        remaining -= 1
                    }
                }
            }
        case .sixteenBit:
            let ptr = rawPtr.assumingMemoryBound(to: UInt16.self)
            let rowElems = rowBytes / MemoryLayout<UInt16>.stride
            let totalElems = h * rowElems
            var remaining = w
            for y in 0..<h where remaining > 0 {
                for x in 0..<w where result[x] == nil {
                    let offset = y * rowElems + x * cpp
                    if offset < totalElems && ptr[offset] <= 32767 {
                        result[x] = y
                        remaining -= 1
                    }
                }
            }
        default:
            // Fallback using generic pixel access
            for x in 0..<w {
                for y in 0..<h {
                    if pixelIntensity8(mask, x: x, y: y) <= 127 {
                        result[x] = y
                        break
                    }
                }
            }
        }
        return result
    }

    /// Simple pixel intensity reader for fallback.
    static func pixelIntensity8(_ img: PixelatedImage, x: Int, y: Int) -> UInt8 {
        switch img.imageData {
        case .eightBit(let buf):
            let cpp = img.componentsPerPixel
            let offset = y * img.width * cpp + x * cpp
            guard offset < buf.count else { return 0 }
            return buf[offset]
        case .sixteenBit(let buf):
            let cpp = img.componentsPerPixel
            let offset = y * img.width * cpp + x * cpp
            guard offset < buf.count else { return 0 }
            return UInt8(min(255, buf[offset] >> 8))
        default:
            return 0
        }
    }

    /// Threshold a potentially anti-aliased mask to pure binary.
    static func thresholdToBinary(_ image: PixelatedImage) -> PixelatedImage {
        let w = image.width
        let h = image.height
        let horizonY = extractHorizonY(from: image)
        let mat = PixelatedImageBridge.binaryHorizonMask(
            width: Int32(w), height: Int32(h), horizonY: horizonY
        )
        return PixelatedImage(mat: mat)!
    }

    /// Self-score a mask without a reference: smoothness + coverage + plausibility.
    static func selfScore(mask: PixelatedImage, imageHeight: Int) -> Double {
        selfScore(horizonY: extractHorizonY(from: mask), imageHeight: imageHeight)
    }

    static func selfScore(horizonY: [Int?], imageHeight: Int) -> Double {
        let defined = horizonY.compactMap { $0 }
        guard !defined.isEmpty else { return 0 }

        // Coverage: fraction of columns with a defined horizon
        let coverage = Double(defined.count) / Double(horizonY.count)

        // Smoothness: 1 / (1 + mean absolute column-to-column diff)
        let diffs = zip(defined.dropLast(), defined.dropFirst()).map { abs($0 - $1) }
        let meanDiff = diffs.isEmpty ? 0 : Double(diffs.reduce(0, +)) / Double(diffs.count)
        let smoothness = 1.0 / (1.0 + meanDiff)

        // Plausibility: edge-only, like `horizonConfidence`.  No preference between mid-frame and
        // low lines: a centre bias made a flat mid-frame line beat the real, rougher skyline.
        let avgY = Double(defined.reduce(0, +)) / Double(defined.count)
        let heightFrac = avgY / Double(imageHeight)
        let edgeDistance = min(heightFrac, 1.0 - heightFrac)
        let plausibility = (edgeDistance - edgeRejectFloor) / (edgeRejectCeiling - edgeRejectFloor)
        let clampedPlausibility = max(0.05, min(1.0, plausibility))

        // A line pressed against a frame edge is the boundary, not a skyline: it must not win.
        let edgeFactor = edgeDistance < edgeRejectFloor ? 0.25 : 1.0

        return edgeFactor * (0.3 * coverage + 0.4 * smoothness + 0.3 * clampedPlausibility)
    }

    /// Opening radius, in working-size pixels, for `withoutPointStars`.
    static let starSuppressionRadius = 2

    /// Grayscale opening (erode then dilate, square window of 2r+1) of each channel of an
    /// 8-bit rendering of `image`.  Bright features narrower than the window, which is what
    /// a star is at working size, vanish; edges and wider glow are kept.  Returns the input
    /// unchanged when it cannot be read or `radius` is 0.
    static func withoutPointStars(_ image: PixelatedImage, radius: Int) -> PixelatedImage {
        guard radius > 0 else { return image }
        let img8 = image.mat.ensureEightBit().flatMap { PixelatedImage(mat: $0) } ?? image
        guard case .eightBit(let buf) = img8.imageData else { return image }
        let w = img8.width, h = img8.height, cpp = img8.componentsPerPixel
        let stride = img8.bytesPerRow
        guard w > 2 * radius, h > 2 * radius, cpp >= 1 else { return image }
        var plane = [UInt8](repeating: 0, count: w * h * cpp)
        for y in 0..<h {
            for i in 0..<(w * cpp) { plane[y * w * cpp + i] = buf[y * stride + i] }
        }
        let opened = openedPlane(plane, width: w, height: h, channels: cpp, radius: radius)
        var pixels = opened
        return pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let out = PixelatedImage(mat: MatWrapper(
                    width: w, height: h,
                    cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: Int32(cpp)),
                    bytesPerRow: w * cpp, data: base, takeOwnership: true))
            else { return image }
            return out
        }
    }

    /// Per-channel grayscale opening of tightly packed 8-bit `plane`.
    static func openedPlane(_ plane: [UInt8], width w: Int, height h: Int,
                            channels cpp: Int, radius r: Int) -> [UInt8] {
        func pass(_ src: [UInt8], horizontal: Bool, takeMin: Bool) -> [UInt8] {
            var dst = src
            let lineCount = horizontal ? h : w
            let len = horizontal ? w : h
            let step = horizontal ? cpp : w * cpp
            let lineStep = horizontal ? w * cpp : cpp
            for line in 0..<lineCount {
                for c in 0..<cpp {
                    let base = line * lineStep + c
                    for i in 0..<len {
                        let lo = max(0, i - r), hi = min(len - 1, i + r)
                        var v = src[base + lo * step]
                        if lo < hi {
                            for j in (lo + 1)...hi {
                                let q = src[base + j * step]
                                if takeMin ? q < v : q > v { v = q }
                            }
                        }
                        dst[base + i * step] = v
                    }
                }
            }
            return dst
        }
        var p = pass(plane, horizontal: true, takeMin: true)
        p = pass(p, horizontal: false, takeMin: true)
        p = pass(p, horizontal: true, takeMin: false)
        return pass(p, horizontal: false, takeMin: false)
    }

    /// Scale image for processing.
    static func scaleForProcessing(
        _ image: PixelatedImage,
        maxDim: Int
    ) -> (image: PixelatedImage, scaleX: Double, scaleY: Double) {
        let w = image.width
        let h = image.height
        if w <= maxDim && h <= maxDim {
            return (image, 1.0, 1.0)
        }
        let scale = Double(maxDim) / Double(max(w, h))
        let newW = max(1, Int(Double(w) * scale))
        let newH = max(1, Int(Double(h) * scale))
        if let scaled = image.mat.downScale(to: UInt(newW), height: UInt(newH)) {
            if let pi = PixelatedImage(mat: scaled) {
                return (pi, Double(newW) / Double(w), Double(newH) / Double(h))
            }
        }
        return (image, 1.0, 1.0)
    }

    /// Scale horizon Y from one resolution to another.
    static func scaleHorizonY(
        _ horizonY: [Int?],
        fromWidth: Int,
        toWidth: Int,
        scaleY: Double
    ) -> [Int?] {
        var result = [Int?](repeating: nil, count: toWidth)
        for x in 0..<toWidth {
            let srcX = Int(Double(x) * Double(fromWidth) / Double(toWidth))
            let clamped = min(max(srcX, 0), fromWidth - 1)
            if let y = horizonY[clamped] {
                result[x] = Int(Double(y) / scaleY)
            }
        }
        return result
    }
}
