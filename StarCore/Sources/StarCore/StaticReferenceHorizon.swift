import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// The one horizon mask a stationary sequence shares between its frames, in
/// `<temp>/horizonReference/`.  It has two files, told apart by name:
///
/// - `reference.tiff` is the user's painting.  The horizon merge never writes it.
/// - `computed.tiff` is the merge's own result, kept so that a later run does not merge again.
///
/// A painted reference supersedes a computed one wherever both exist.  Older versions saved the
/// merge's result as `reference.tiff` too; such a file is not painted when nothing the user made
/// sits beside it and `Config.hasStaticReferenceHorizon` is off.
public enum StaticReferenceHorizon {

    public static let paintedName = "reference.tiff"
    public static let computedName = "computed.tiff"

    /// Whether a stationary sequence has a painted reference on disk, whatever its config flag
    /// says: `reference.tiff`, with the flag or the painter's per-frame marker to vouch for it.
    public static func paintedExistsOnDisk(config: Config) -> Bool {
        guard !config.tripodHeadWasMoving,
              let directory = config.dirForImage(ofType: .userHorizon, atSize: .original),
              FileManager.default.fileExists(atPath: "\(directory)/\(paintedName)")
        else { return false }
        return HorizonAutomaticMask.staticReferenceIsPainted(
          config: config, referenceDir: URL(fileURLWithPath: directory))
    }

    /// Whether a painted reference replaces horizon detection and the horizon merge.
    public static func replacesDetection(config: Config) -> Bool {
        !config.tripodHeadWasMoving
          && (config.hasStaticReferenceHorizon || paintedExistsOnDisk(config: config))
    }

    /// `config` with `hasStaticReferenceHorizon` set when a painted reference is on disk.
    public static func repaired(_ config: Config) -> Config {
        guard !config.hasStaticReferenceHorizon, paintedExistsOnDisk(config: config)
        else { return config }
        var repaired = config
        repaired.hasStaticReferenceHorizon = true
        return repaired
    }

    /// Set the flag in the managed config when a painted reference is on disk without it (a
    /// painting whose client never set it).  Called before a run takes its settings.
    @MainActor
    public static func repairFlag(in configManager: ConfigManager) {
        let config = configManager.config()
        let fixed = repaired(config)
        guard fixed.hasStaticReferenceHorizon != config.hasStaticReferenceHorizon else { return }
        Log.i("repaired hasStaticReferenceHorizon: \(config.tempOutputPath) holds a painted " +
              "reference horizon but the config did not say so")
        configManager.update(fixed)
    }

    /// The shared mask to read from `directory`: the painted one, else, where `includeComputed`
    /// (a stationary sequence), the merge's.  Nil when there is neither.
    static func sharedPath(inDirectory directory: String, includeComputed: Bool) -> String? {
        let names = includeComputed ? [paintedName, computedName] : [paintedName]
        return names.map { "\(directory)/\($0)" }
          .first { FileManager.default.fileExists(atPath: $0) }
    }
}
