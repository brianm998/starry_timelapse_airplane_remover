/*
 CorpusSimulatedBand.swift — corpus-eval's `band-simulated` path: the painter's first pass on
 bands simulated from the painted mask (`BandFit.makeBands`), so every painted sample is scored.
*/

import Foundation
import StarCore

extension CorpusEvaluator {
    /// The simulated bands scored: `BandFit.makeBands` names.
    static let simulatedBandNames = ["follow±250", "straight±400"]

    /// The painter's band fit on both simulated bands of every masked frame (for a stationary
    /// sample, of its `masked`-role frames only: the others share the mask and cost a fit each).
    /// A frame whose mask has no ground gives no band; empty when no frame does.
    func bandSimulated(_ s: CorpusSample, _ work: [Work],
                       _ precision: Precision, _ keepOverlay: Bool) async throws -> [Evaluated] {
        let frames = s.kind == "stationary" ? work.filter { $0.frame.role == "masked" } : work
        // A stationary sample's one mask is read once.
        let shared: SkyMask? = s.kind == "stationary" ? try loadMask(work[0].mask) : nil
        let results = try await concurrently(frames) { i, item -> [FrameResult] in
            let input = inputPath(item.frame)
            let image = try loadImage(input.path)
            let painted = try fit(shared ?? loadMask(item.mask), width: image.width,
                                  height: image.height, maskPath: item.mask)
            // A row equal to the height is a column without ground.
            let ref: [Int?] = painted.horizonRows().map { $0 < image.height ? $0 : nil }
            guard ref.contains(where: { $0 != nil }) else { return [] }
            let bands = BandFit.makeBands(ref: ref, height: image.height)
            let name = (item.frame.path as NSString).lastPathComponent
            var out: [FrameResult] = []
            for (j, bandName) in Self.simulatedBandNames.enumerated() {
                guard let band = bands.first(where: { $0.name == bandName }) else {
                    throw CorpusError("BandFit.makeBands gives no band \(bandName)")
                }
                let detected = try await bandLine(s, image: image, path: input.path,
                                                  top: band.top, bottom: band.bot)
                let overlay = keepOverlay
                    ? try Overlay(image: image, painted: painted.horizonRows(),
                                  detected: detected.horizonRows(), sourceHeight: image.height)
                    : nil
                out.append(FrameResult(
                    precision: item.precision, order: i * Self.simulatedBandNames.count + j,
                    name: "\(name) \(bandName)",
                    metrics: CorpusScoring.score(
                        detected: detected, painted: painted, precision: item.precision),
                    reduced: input.reduced, overlay: overlay))
            }
            return out
        }
        // `rows` counts one frame per result; here each frame has one result per band.
        return rows(s, path: "band-simulated", results.flatMap { $0 }, work, precision).map {
            var evaluated = $0
            evaluated.row.frameCount /= Self.simulatedBandNames.count
            return evaluated
        }
    }

    /// The band-driven detector's line on `image` as a mask; a line of the wrong width or without
    /// ground fails the run.
    func bandLine(_ s: CorpusSample, image: PixelatedImage, path: String,
                  top: [Int32], bottom: [Int32]) async throws -> SkyMask {
        let line = try await detectors.bandGuided(image, top, bottom)
        guard line.count == image.width, line.contains(where: { $0 >= 0 }) else {
            throw CorpusError("Corpus sample \(s.id): the band-guided line of \(path) is "
                                + "\(line.count) columns or has no ground")
        }
        return SkyMask(rows: line.map { $0 < 0 ? image.height : Int($0) }, height: image.height)
    }
}
