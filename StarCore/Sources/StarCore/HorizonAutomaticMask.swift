import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// The automatic horizon mask as it was before the user's edit, kept so that a horizon
/// submission can carry it.
///
/// It lives in `<temp>/horizonAuto/`, not in `horizonReference/`: anything beside
/// `reference.tiff` there, other than the merge's `computed.tiff` and the tuned parameters,
/// marks that file as painted (`staticReferenceIsPainted`).
/// A stationary sequence keeps one, `reference.tiff`; a moving one keeps one per frame, named
/// like the frame's painted reference.
enum HorizonAutomaticMask {

    static let staticName = "reference.tiff"

    static func directory(_ config: Config) -> String {
        "\(config.tempOutputPath)/horizonAuto"
    }

    /// Whether `horizonReference/` of a stationary sequence holds anything the user made.
    /// `reference.tiff` alone is an automatic merge saved by an older version.
    static func staticReferenceIsPainted(config: Config, referenceDir: URL) -> Bool {
        if config.hasStaticReferenceHorizon { return true }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: referenceDir.path)) ?? []
        return names.contains {
            $0 != staticName && $0 != StaticReferenceHorizon.computedName
              && $0 != HorizonTunedParameters.jsonFilename && !$0.hasPrefix(".")
        }
    }
}

extension FrameHorizonProcessor {

    /// Keep a copy of the mask the painter starts from, while it is still the automatic one.
    /// Does nothing once the user has painted, and never computes a mask.  A failure is only
    /// logged: painting must not depend on it.
    func captureAutomaticHorizon() async {
        let config = await configManager.config()
        guard let referencePath = config.dirForImage(ofType: .userHorizon, atSize: .original)
        else { return }
        let referenceDir = URL(fileURLWithPath: referencePath)

        func painted() -> Bool {
            config.tripodHeadWasMoving
              ? existingPerFrameReference(in: referenceDir) != nil
              : HorizonAutomaticMask.staticReferenceIsPainted(config: config,
                                                              referenceDir: referenceDir)
        }
        guard !painted(),
              let name = config.tripodHeadWasMoving
                ? imageAccessor.referenceFileName(frameIndex: frameIndex)
                : HorizonAutomaticMask.staticName
        else { return }

        var seed: PixelatedImage?
        if !config.tripodHeadWasMoving,
           let shared = StaticReferenceHorizon.sharedPath(inDirectory: referenceDir.path,
                                                          includeComputed: true)
        {
            seed = PixelatedImage(filename: shared)
        }
        for type in [FrameViewMode.mergedHorizon, .horizon] where seed == nil {
            // asking first keeps a frame with no mask from being retried and logged
            if imageAccessor.imageExists(frameIndex: frameIndex, ofType: type, atSize: .original) {
                seed = try? await imageAccessor.load(
                  frameIndex: frameIndex, type: type, atSize: .original)
            }
        }
        // asked again: a painting may have been saved while the mask was loading
        guard let seed, !painted() else { return }

        let directory = HorizonAutomaticMask.directory(config)
        let path = "\(directory)/\(name)"
        do {
            try FileManager.default.createDirectory(atPath: directory,
                                                    withIntermediateDirectories: true)
            if !seed.writeTIFFEncoding(toFilename: path) {
                Log.w("frame \(frameIndex) could not keep the automatic horizon at \(path)")
            }
        } catch {
            Log.w("frame \(frameIndex) could not keep the automatic horizon: \(error)")
        }
    }
}
