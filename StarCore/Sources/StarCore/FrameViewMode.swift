import Foundation
import logging
#if canImport(SwiftUI)
import SwiftUI
#endif


// different ways that an individual frame from a sequence can be displayed
public enum FrameViewMode: String,
                           Equatable,
                           CaseIterable,
                           Sendable,
                           Codable,
                           Identifiable
{
    public var id: Self { self }

    case original               // source frame with no changes
    case horizon                // computed horizon mask
    case mergedHorizon          // median merged and maybe aligned horizon mask from neighbors
    case userHorizon            // user-defined horizon mask from horizonReference/
    case consensusHorizon       // a moving sequence's horizon consensus, drawn as a mask
    case starAligned            // star aligned neighbor frame
    case failedStarAligned      // failed star aligned neighbor frame
    case earthAligned           // earth aligned neighbor frame
    case failedEarthAligned     // failed earth aligned neighbor frame
    case subtraction            // the result of subtracting a star aligned neighbor frame
    case blobs                  // blobs detected from the subtraction frame
    case validation             // an image of exactly what pixels have been identified as unwanted
    case removeMask             // the remove mask created from the validation image
    case autoProcessed          // .automatic(false) CleanMode
    case autoSelectiveProcessed // .autoamtic(true) CleanMode
    case selectiveProcessed     // .selective CleanMode
    case dirtyProcessed         // .dirty CleanMode
    case final              // the final processed image, 
                                // the remove mask is used as a layer mask for the aligned neighbor
           
#if canImport(SwiftUI)
    public var localizedName: LocalizedStringKey {
        LocalizedStringKey(rawValue)
    }
#endif

    /// True for image types that represent horizon masks.
    /// These must always be CV_8UC1 (single-channel 8-bit grayscale).
    public var isHorizonMask: Bool {
        switch self {
        case .horizon, .mergedHorizon, .userHorizon, .consensusHorizon: true
        default: false
        }
    }

    /// True for full-size intermediates that are only a cache: when one is missing or
    /// fails to decode, `loadOrCreateAlignedImage` recomputes it. They are written
    /// uncompressed and without fsync (see `PixelatedImage.writeCacheTIFF`), and mostly
    /// not at all, because nothing reads them back (`Config.keepsAlignedReference`).
    public var isRecomputableCache: Bool {
        switch self {
        case .starAligned, .earthAligned: true
        default: false
        }
    }

    /// True for the processed images that exist only to become the final frame.
    public var isProcessedOutput: Bool {
        switch self {
        case .autoProcessed, .autoSelectiveProcessed, .selectiveProcessed, .dirtyProcessed: true
        default: false
        }
    }

    /// True for full-size intermediates that must never be lossy: masks, aligned merges, the
    /// subtraction and the validation/remove masks. At original size they are written as TIFF
    /// whatever the source format (`ImageAccessor.dirAndNameForImage`), so a JPEG sequence is
    /// processed from the same pixels a TIFF sequence would give. The output types and
    /// `.original` keep the source's format.
    public var isLosslessIntermediate: Bool {
        switch self {
        case .horizon, .mergedHorizon, .userHorizon, .consensusHorizon,
             .starAligned, .failedStarAligned, .earthAligned, .failedEarthAligned,
             .subtraction, .validation, .removeMask:
            true
        default:
            false
        }
    }

    /// The painted (or hard to recompute) types whose pre-TIFF files, named with the source
    /// frame's extension, are still read when no TIFF exists.
    var hasLegacySourceExtensionName: Bool {
        switch self {
        case .horizon, .mergedHorizon, .userHorizon: true
        default: false
        }
    }

    public var shortName: String {
        switch self {
        case .original:
            "original"
        case .subtraction:
            "subtracted"
        case .blobs:
            "blob"
        case .removeMask:
            "rmask"
        case .validation:
            "valid"
        case .autoProcessed:
            "autoProcessed"
        case .autoSelectiveProcessed:
            "autoSelectiveProcessed"
        case .selectiveProcessed:
            "selectiveProcessed"
        case .dirtyProcessed:
            "dirtyProcessed"
        case .final:
            "final"
        case .starAligned:
            "starAligned"
        case .failedStarAligned:
            "failedStarAligned"
        case .earthAligned:
            "earthAligned"
        case .failedEarthAligned:
            "failedEarthAligned"
        case .horizon:
            "horizon"
        case .mergedHorizon:
            "mergedHorizon"
        case .userHorizon:
            "userHorizon"
        case .consensusHorizon:
            "consensusHorizon"
        }
    }

    /// The mode's name in the user's language, from the catalogue (`view_mode.<case name>`, which the desktop client reads too).
    /// It was a switch of English literals, so every picker and "not found" line of the gui said "final processed frame" in any language.
    public var longName: String {
        switch self {
        case .original: localized("view_mode.original")
        case .horizon: localized("view_mode.horizon")
        case .mergedHorizon: localized("view_mode.mergedHorizon")
        case .userHorizon: localized("view_mode.userHorizon")
        case .consensusHorizon: localized("view_mode.consensusHorizon")
        case .starAligned: localized("view_mode.starAligned")
        case .failedStarAligned: localized("view_mode.failedStarAligned")
        case .earthAligned: localized("view_mode.earthAligned")
        case .failedEarthAligned: localized("view_mode.failedEarthAligned")
        case .subtraction: localized("view_mode.subtraction")
        case .blobs: localized("view_mode.blobs")
        case .validation: localized("view_mode.validation")
        case .removeMask: localized("view_mode.removeMask")
        case .autoProcessed: localized("view_mode.autoProcessed")
        case .autoSelectiveProcessed: localized("view_mode.autoSelectiveProcessed")
        case .selectiveProcessed: localized("view_mode.selectiveProcessed")
        case .dirtyProcessed: localized("view_mode.dirtyProcessed")
        case .final: localized("view_mode.final")
        }
    }
}

extension FrameViewMode {
    /// Whether a 16-bit image of this type is auto-levelled (min/max stretched) when it is
    /// turned into a preview, thumbnail or display copy. True only for the near-black debug
    /// types that are shown to be seen; every other type is shown as it is.
    public var previewsAreStretched: Bool {
        switch self {
        case .subtraction, .blobs, .validation, .removeMask: return true
        default: return false
        }
    }
}
