import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession, URLRequest live here on Linux
#endif
import logging
import StarCppBridge
#if canImport(SwiftUI)
import SwiftUI
#endif

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

 */

/*

 We need a config manager class

 an main actor which holds a config

 and knows how to save it again

 use this same config manager for all config accesses

 use this to allow changes in config at runtime in the gui to be used by StarCore

 The config manager can give the latest config, which is then used within a method

 save and load config in background
 
 */

@MainActor 
public class ConfigManager {
    private var _jsonFilename: String

    private var _config: Config

    private var updateCallbacks: [(Config) -> Void] = []

    /// Shared state for adaptive horizon parameter search across frames.
    /// This allows subsequent frames to narrow their search based on what worked
    /// for previous frames in the same sequence.
    public let adaptiveHorizonState = AdaptiveHorizonState()

    /// Shared SQLite database for neighbor homography results.
    /// All frames in a sequence share one instance via their shared ConfigManager.
    public let homographyDatabase: HomographyDatabase

    public init() {
        _jsonFilename = ""
        _config = Config()
        homographyDatabase = HomographyDatabase(tempOutputPath: _config.tempOutputPath)
    }

    public init(configFilename: String, config: Config) {
        self._jsonFilename = configFilename
        self._config = Config.validatedAndLogged(config)
        homographyDatabase = HomographyDatabase(tempOutputPath: config.tempOutputPath)
    }

    public init(configFilename: String) throws {
        self._jsonFilename = configFilename
        if FileManager.default.fileExists(atPath: _jsonFilename) {
            self._config = Config.validatedAndLogged(try Config.read(fromJsonFilename: _jsonFilename))
        } else {
            self._config = Config()
        }
        homographyDatabase = HomographyDatabase(tempOutputPath: _config.tempOutputPath)
    }

    public func onUpdate(closure: @escaping @Sendable (Config) -> Void) {
        updateCallbacks.append(closure)
    }

    /// How many update callbacks are registered, for tests.
    public var updateCallbackCount: Int { updateCallbacks.count }
    
    /// Write the current config now, on the calling thread.
    ///
    /// Blocking, and deliberately so: this is the explicit "it must be on disk
    /// when this returns" call, used by session setup and the quit path.
    /// `update` no longer goes through it — see ``scheduleSave()``.
    public func save() throws {
        try _config.writeJson(named: _jsonFilename, overwrite: true)
    }

    /// The error of the last queued write, nil once a later write succeeds.
    private var lastSaveError: Error?

    /// Whether the user has been told that a queued write failed: once is enough for one
    /// session, however many settings they go on to change.
    private var reportedSaveFailure = false

    /// Drives the coalescing background writer.  Non-nil while a drain is running.
    private var saveTask: Task<Void, Never>?

    /// Set by `scheduleSave`, cleared by the drain loop as it picks the work up.
    private var savePending = false

    /// Queue a write of the current config, off the main actor.
    ///
    /// `update` used to call `save()` inline.  Every settings control's `didSet`
    /// ends in `update`, so each keystroke in the settings sheet did a JSON
    /// encode of all 93 properties and a blocking file write on the main actor —
    /// 0.66 ms on an idle disk, and unbounded while a run is saturating the very
    /// directory being written to.
    ///
    /// Only one drain runs at a time and it re-reads `_config` on each pass
    /// rather than writing a queued snapshot, so a burst of keystrokes collapses
    /// into a single write of the newest value and no stale config can ever land
    /// after a fresher one.
    private func scheduleSave() {
        savePending = true
        guard saveTask == nil else { return }   // an in-flight drain will pick it up
        saveTask = Task { @MainActor [weak self] in
            while let self, self.savePending {
                self.savePending = false
                let snapshot = self._config
                let filename = self._jsonFilename
                let error: Error? = await Task.detached(priority: .utility) {
                    do { try snapshot.writeJson(named: filename, overwrite: true); return nil }
                    catch { return error }
                }.value
                if let error {
                    Log.e("could not write \(filename): \(error)")
                    // Told here, where every client's queued writes fail, so that neither the
                    // daemon nor the gui can answer OK to a change and say nothing.
                    if !self.reportedSaveFailure {
                        self.reportedSaveFailure = true
                        await StarWarnings.shared.post(
                          .settingsSaveFailed(reason: error.localizedDescription))
                    }
                }
                self.lastSaveError = error
            }
            self?.saveTask = nil
        }
    }

    /// Wait for every queued write to reach disk.
    ///
    /// A fresh drain can start while this is waiting, hence the loop: it returns
    /// only once nothing is outstanding.
    public func flush() async throws {
        while let task = saveTask {
            await task.value
        }
        if let error = lastSaveError { throw error }
    }

    /// Write the current config now, for callers with no async context to await
    /// from — `applicationWillTerminate` being the one that matters.
    ///
    /// Any drain still in flight writes `_config` as it stands when it gets
    /// there, which is the same value or newer, so letting it run on is safe.
    public func flushSynchronously() throws {
        savePending = false
        try save()
    }

    public func jsonFilename() -> String { _jsonFilename }
    
    public func config() -> Config { _config }

    /// Replace the managed config and notify observers.
    ///
    /// The in-memory value and the observer callbacks are updated synchronously,
    /// so anything reading `config()` or reacting to the change sees it before
    /// this returns.  The **write is asynchronous and coalesced** — see
    /// ``scheduleSave()``.  Callers that need the file on disk before they carry
    /// on must `await flush()` (or `flushSynchronously()` with no async context).
    ///
    /// `save()` writes to the filename this manager was built with, wherever that points: a
    /// bare name lands under `tempOutputPath`, and a name carrying a directory names its own
    /// destination, relative or absolute.  Pass `save: false` only when the write itself is
    /// unwanted — the value being set is re-derived on every open, say, or the caller
    /// persists the config somewhere else.
    ///
    /// It was not always safe for an absolute path.  Until e262031c, `Config.writeJson`
    /// asked whether the filename had `tempOutputPath` as a prefix and appended it to
    /// `tempOutputPath` when it did not, so an absolute session path (as stard uses) landed
    /// somewhere bogus — which is what `save: false` was originally reaching for at stard's
    /// call sites.  `WriteJsonTests` pins the current behaviour at both layers.
    public func update(_ config: Config, save shouldSave: Bool = true) {
        let config = Config.validatedAndLogged(config)
        self._config = config
        if shouldSave { scheduleSave() }
        for callback in updateCallbacks {
            callback(config)
        }
    }

    /// Change the config and return it as it now stands.  The read, the edit and the write happen in
    /// one main-actor step: doing them as read / `await` / write let two changes interleave, and the
    /// second write put back what the first had changed.
    @discardableResult
    public func mutate(save shouldSave: Bool = true, _ change: @Sendable (inout Config) -> Void) -> Config {
        var config = self._config
        change(&config)
        update(config, save: shouldSave)
        return self._config
    }

    /// Sets one frame's clean-method override.
    public func setPixelReplacementOverride(_ cleanMethod: CleanMethod, forFrame frameIndex: Int) {
        mutate { $0.pixelReplacementOverrides[frameIndex] = cleanMethod }
    }
}

public struct Config: Codable, Sendable {
 
    public init() {
        self.outputPath = "."
        self.tempOutputPath = "."
        self.cleanMethod = .automatic(false)
        self.detectionType = .strong
        //self.numConcurrentRenders = 0
        self.imageSequenceDirname = ""
        self.imageSequencePath = ""
        self.writeOutlierGroupFiles = false
        self.writeFramePreviewFiles = false
        self.writeFrameProcessedPreviewFiles = false
        self.writeFrameThumbnailFiles = false
    }

    // returns a stored json config file
    public static func read(fromJsonFilename filename: String) throws -> Config {
        let config_url = NSURL(fileURLWithPath: filename, isDirectory: false) as URL

        let config_data = try Data(contentsOf: config_url)
        //let (config_data, _) = try await URLSession.shared.data(for: URLRequest(url: config_url))
        let decoder = JSONDecoder()
        let config = try decoder.decode(Config.self, from: config_data)

        return config
    }

    /// The config already saved at `path`, or nil when there is no file.  A file that exists but does not
    /// decode is renamed to `<path>.unreadable-<yyyyMMdd-HHmmss>` (nothing is lost) and nil is returned,
    /// so the open goes on as a new sequence.
    public static func loadExisting(atJsonPath path: String) -> Config? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        do {
            return try read(fromJsonFilename: path)
        } catch {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let aside = "\(path).unreadable-\(formatter.string(from: Date()))"
            do {
                try FileManager.default.moveItem(atPath: path, toPath: aside)
                Log.w("saved config \(path) is unreadable (\(error)); kept as \(aside), opening as new")
            } catch {
                Log.w("saved config \(path) is unreadable and could not be moved aside: \(error)")
            }
            return nil
        }
    }

    /// `saved`, with the location facts taken from `fresh` and the four write-files flags OR-ed
    /// (a client that needs previews gets them; a `false` cannot be told from "unset").
    public static func reopened(saved: Config, location fresh: Config) -> Config {
        var config = saved
        config.outputPath = fresh.outputPath
        config.tempOutputPath = fresh.tempOutputPath
        config.imageSequencePath = fresh.imageSequencePath
        config.imageSequenceDirname = fresh.imageSequenceDirname
        config.writeOutlierGroupFiles = saved.writeOutlierGroupFiles || fresh.writeOutlierGroupFiles
        config.writeFramePreviewFiles = saved.writeFramePreviewFiles || fresh.writeFramePreviewFiles
        config.writeFrameProcessedPreviewFiles = saved.writeFrameProcessedPreviewFiles || fresh.writeFrameProcessedPreviewFiles
        config.writeFrameThumbnailFiles = saved.writeFrameThumbnailFiles || fresh.writeFrameThumbnailFiles
        return config
    }

    public init(
      outputPath: String?,
      cleanMethod: CleanMethod = .automatic(false),
      detectionType: DetectionType = .strong,
      imageSequenceName: String,
      imageSequencePath: String,
      writeOutlierGroupFiles: Bool,
      writeFramePreviewFiles: Bool,
      writeFrameProcessedPreviewFiles: Bool,
      writeFrameThumbnailFiles: Bool
    ) {
        let prefix = "star_temp_\(imageSequenceName)"
        
        if let outputPath {
            self.tempOutputPath = "\(outputPath)/\(prefix)"
            self.outputPath = outputPath
        } else {
            self.tempOutputPath = "./\(prefix)"
            self.outputPath = "."
        }
        
        self.cleanMethod = cleanMethod
        self.detectionType = detectionType
        self.imageSequenceDirname = imageSequenceName
        self.imageSequencePath = imageSequencePath
        self.writeOutlierGroupFiles = writeOutlierGroupFiles
        self.writeFramePreviewFiles = writeFramePreviewFiles
        self.writeFrameProcessedPreviewFiles = writeFrameProcessedPreviewFiles
        self.writeFrameThumbnailFiles = writeFrameThumbnailFiles
    }

    // the base dir under which to create dir(s) for output sequence(s)
    public var outputPath: String

    // the base dir under which to create dir(s) for output sequence(s)
    public var tempOutputPath: String

    // the default pixel replement method for this sequence
    public var cleanMethod: CleanMethod

    // any frame specific overrides to the default pixel replacement method
    // indexed by frame number
    public var pixelReplacementOverrides: [Int:CleanMethod] = [:]

    public func cleanMethod(for frameIndex: Int) -> CleanMethod {
        if let method = pixelReplacementOverrides[frameIndex] {
            method
        } else {
            cleanMethod
        }
    }

    // per-frame overrides for numberStaticNeighborFrames, indexed by frame number.
    // allows specific frames to use a larger (or smaller) neighbor count for the
    // merged horizon computation without slowing down the whole sequence.
    public var staticNeighborFrameOverrides: [Int:Int] = [:]

    public func numberStaticNeighborFrames(for frameIndex: Int) -> Int {
        if let override = staticNeighborFrameOverrides[frameIndex] {
            override
        } else {
            numberStaticNeighborFrames
        }
    }

    // per-frame overrides for numberAlignedNeighborFrames, indexed by frame number.
    // allows specific frames to use a different neighbor count for star alignment
    // without changing the default for the whole sequence.
    public var alignedNeighborFrameOverrides: [Int:Int] = [:]

    public func overriddenNeighborCount(for frameIndex: Int) -> Bool {
        if let _ = alignedNeighborFrameOverrides[frameIndex] {
            return true
        } else {
            return false
        }
    }
    
    public func numberAlignedNeighborFrames(for frameIndex: Int) -> Int {
        if let override = alignedNeighborFrameOverrides[frameIndex] {
            override
        } else {
            numberAlignedNeighborFrames
        }
    }
    
    // used with CleanMethod.selective and .automatic(true)
    public var detectionType: DetectionType

    // was the tripod head static, or moving?  Static assumed when not set.
    public var tripodHeadWasMoving: Bool = false
    
    // the name of the directory containing the input sequence
    public var imageSequenceDirname: String

    // where the input image sequence dir lives
    public var imageSequencePath: String
    
    // write out individual outlier group images
    public var writeOutlierGroupFiles: Bool

    public var writeOutlierClassificationValues: Bool = false
    
    // write out a preview file for each frame
    public var writeFramePreviewFiles: Bool

    // write out a processed preview file for each frame
    public var writeFrameProcessedPreviewFiles: Bool

    // write out a small thumbnail preview file for each frame
    public var writeFrameThumbnailFiles: Bool

    /// Write each frame's output image, rather than only its outlier data.
    ///
    /// False is star's "analyse but do not render" mode, driven by the cli's
    /// `--skip-output-files`: `FrameAirplaneRemover.finishAuto` and `finishSelective`
    /// both write the outlier remove reasons and, if asked, the classification value
    /// CSV, and then return before writing any image.  Useful for gathering classifier
    /// training data over a sequence there is no intention of rendering.
    ///
    /// It saves the image writes rather than the work behind them: the outliers come out
    /// of subtracting the merged frame, so the alignment and the merge still run.  It is
    /// also only meaningful for a `cleanMethod` where `usesOutliers` is true — under
    /// `.automatic(false)` there is no outlier data, so a run writes nothing whatsoever.
    ///
    /// Like every other config field the command line can set, this is saved into
    /// config.json, so a resume that does not repeat `--skip-output-files` still skips
    /// them.  That is why that flag, unlike star's other `@Flag`s, has a `--no-` form:
    /// without one, a single `-s` run would leave a config that could never render again.
    /// The gui always renders and ignores this.
    public var writeOutputFiles: Bool = true

    /// The quality (1...100) the output JPEG frames are written at. nil means the same as the
    /// input's (`ImageAccessor.outputJPEGQuality`, learnt from the sequence); a value overrides it.
    /// Only JPEG sequences have outputs it applies to.
    public var outputJPEGQuality: Int? = nil

    /// Whether a run that finds its settings have changed since the artifacts on disk were
    /// built throws those artifacts away and rebuilds them.
    ///
    /// On, which is what a settings change means: raise `alignmentMaxKeypoints` and every
    /// frame should be detected again, or the setting silently does nothing to the frames
    /// already done.  `FrameGraphBuilder.invalidateStaleArtifacts` is what acts on it, and
    /// `ArtifactInputs` decides what "changed" covers — only settings that change what a
    /// stage *produces*, never the concurrency and memory knobs.
    ///
    /// Off is the answer to "some frames were processed with the old settings — redo
    /// them?" being no.  The frames still to come get the new settings regardless; this is
    /// only about what is already written.  A half-and-half sequence is a real thing to
    /// want — the settings that were right for the first hour of a night are not always
    /// right for the last — and the alternative to offering it is a user who changes one
    /// setting near the end of a long sequence and silently loses the lot.
    ///
    /// Deliberately in `Config` rather than an argument to `process`: it describes how
    /// output is produced, which is what `Config` is for, and it has to reach
    /// `FrameGraphBuilder` through the `ConfigManager` every client already has.
    public var reprocessOnSettingsChange: Bool = true

    /// Whether to use GPU acceleration (Metal, on macOS) for the alignment warp and
    /// median-merge kernels specifically, when the machine has hardware that supports
    /// it — and *only* those two steps. Named `useGPUForMerge` rather than a plain
    /// `useGPU` precisely so it cannot be misread as a single master switch: keypoint
    /// detection has its own separate flags below (`useGPUForSIFT`, `useGPUForAKAZE`),
    /// each with its own default and its own risk profile, and turning this one on or
    /// off has no effect on them.
    ///
    /// On by default when the GPU shares memory with the CPU (see
    /// `GPUCapability.mergeOnByDefault`), off otherwise, a discrete GPU included. A saved value
    /// is read as it is. This is a request, not a guarantee: `GPUCapability.isAvailable`
    /// still gates every call site, so a machine with no usable GPU (or a non-macOS
    /// build, until another backend lands) silently runs the CPU path regardless of
    /// this setting. See `GPUCapability` for how a client shows the user which case
    /// they are in — this flag alone cannot tell them, because "off" and "on but
    /// unsupported" both end up running on the CPU.
    public var useGPUForMerge: Bool = GPUCapability.mergeOnByDefault() && !GPUCapability.mergeForcedOff()

    /// Whether to use a from-scratch, GPU-accelerated reimplementation of SIFT's
    /// Gaussian scale-space pyramid for sky (star) keypoint detection, in place of
    /// OpenCV's own `cv::SIFT`.
    ///
    /// On by default when a compatible GPU is accessible (`hasFullAcceleration`, which
    /// unlike `useGPUForMerge`'s default takes a discrete one too); a deliberately separate flag.
    /// OpenCV's SIFT internals (pyramid construction, extremum refinement,
    /// orientation, descriptor computation) are not exposed by any public API, so
    /// accelerating the pyramid (the ~100% of SIFT's cost the guide measured)
    /// required porting the surrounding algorithm by hand from OpenCV's real source
    /// rather than calling into it — a materially larger behavioral-drift risk than
    /// Tier 1's warp/median-merge kernels, which call the real `cv::warpPerspective`
    /// boundary logic and only replace arithmetic. This is why it ships behind its
    /// own flag rather than folded into `useGPUForMerge`: turning that one on should
    /// not silently opt a sequence into a still-young keypoint detector.
    ///
    /// Still requires `GPUCapability.isAvailable()`, same as `useGPUForMerge`.
    public var useGPUForSIFT: Bool = GPUCapability.hasFullAcceleration()

    /// Whether to use a from-scratch, GPU-accelerated reimplementation of
    /// AKAZE's nonlinear diffusion scale-space pyramid for earth (ground)
    /// keypoint detection, in place of OpenCV's own `cv::AKAZE`.
    ///
    /// Defaults like `useGPUForSIFT`, which is a separate flag for the same reason, and
    /// gated separately from both it and `useGPUForMerge`: OpenCV's AKAZE
    /// internals are not exposed by any public API either, so this is another
    /// from-scratch port validated against real `cv::AKAZE` rather than a
    /// call into it, and it carries the same larger behavioral-drift risk as
    /// the SIFT port — a still-young keypoint detector that `useGPUForMerge`
    /// alone must not silently opt a sequence into.
    ///
    /// Still requires `GPUCapability.isAvailable()`, same as `useGPUForMerge`.
    public var useGPUForAKAZE: Bool = GPUCapability.hasFullAcceleration()

    /// A localized, user-facing sentence describing whether this machine has GPU
    /// hardware any of the `useGPUFor*` flags can actually use — independent of
    /// whether any one of them is currently on or off, so a client can show it right
    /// next to each toggle and make "on but unsupported" visibly different from
    /// "off". See `GPUCapability` for the hardware probe this reads.
    public static func gpuAccelerationStatusText() -> String {
        if let device = GPUCapability.deviceName() {
            return localized("ui.gpu_status_supported", device)
        }
        return localized("ui.gpu_status_unsupported")
    }

    /// Whether this machine has hardware any of the `useGPUFor*` flags can actually
    /// use. A thin re-export of `GPUCapability.isAvailable()` for clients (the
    /// daemon's `Mapping.swift`, in particular) that only import `StarCore` rather
    /// than `StarCppBridge` directly.
    public static var isGPUHardwareAvailable: Bool { GPUCapability.isAvailable() }

    // how far in each direction do we go when doing final processing?
    // used for OutlierGroupFeature data
    public var numberFinalProcessingNeighborsNeeded = 2 // in each direction

    /// The largest value either neighbor-frame field takes (pinned in gherkin/ui/vectors/constants.json).
    public static let maxNeighborFrames = 1000

    /// The largest neighbor-frame count a sequence of `frameCount` frames accepts: `max(1, min(frameCount - 1, 1000))`.
    public static func neighborFrameMax(frameCount: Int) -> Int { max(1, min(frameCount - 1, maxNeighborFrames)) }

    // align this many total neighbor frames for both
    // creating the subtraction image and calculating pixel values during removal
    public var numberAlignedNeighborFrames = 8 // total

    // use when smoothing homography of moving videos
    // smaller values give more smoothing
    public var homographySmoothingEpsilon = 1e-2 // get this right

    // when camera is not moving, use this value instead of
    // numberAlignedNeighborFrames for calculating the merged horizon for each frame
    public var numberStaticNeighborFrames = 16 // total
    
    // this can stay this way more easily now that star supports video import to .tiff directly

    // really this should be filtered with cv::haveImageReader("image.exr");
    // and it is not specific to an image sequence, move it elsewhere
    public var supportedImageFileTypes = [".tif", ".tiff", "jpg", "jpeg", "png", "bmp", "ndr", "ppm", "pgm", "pdm"]

    // Fraction of physical memory that star is allowed to reserve for in-flight ops.
    // Value between 0.1 and 0.95.
    public var maxMatMemoryFraction: Double = 0.85

    // Per-op memory multipliers: rawImageBytes × multiplier = estimated reservation.

    /// Estimated peak memory of one keypoint op, as a multiple of the raw frame.
    ///
    /// Measured rather than guessed: detecting on a 42MP 16-bit 3-channel frame
    /// through `ia_find_features` peaks at 9921MB of process RSS against a 241.3MiB
    /// raw frame — 41.1x, rounded up to 42 so the estimate covers the measurement
    /// rather than sitting just under it. SIFT's scale space is the bulk of that and
    /// costs a near-constant ~210 bytes per pixel of whatever image it is handed, so
    /// the ratio holds across resolutions (36.5x measured at 12MP for the detector
    /// alone). It is therefore NOT true that bigger images need a bigger multiplier.
    ///
    /// Re-confirmed since, one op per fresh process against the real
    /// `ia_find_features` — the only way to size this downward, per `MemoryProbe`.
    /// Whole-op peak (load included), as a multiple of `workingFrameBytes`:
    ///
    ///     12MP sky   2672MB  38.9x   93% of the reservation
    ///     24MP sky   5189MB  37.8x   90%   (5187-5214MB over four runs)
    ///     42MP sky   9666MB  40.0x   95%   (9664-9669MB over three runs)
    ///     24MP earth 2817MB  20.5x   49%
    ///     42MP earth 4511MB  18.7x   45%
    ///
    /// Two things follow. Sky (SIFT) is the binding case: earth (AKAZE) costs about
    /// half, so the shared multiplier covers it with room to spare. And there is only
    /// ~5% headroom at 42MP, so this is not a value to shave — the ratio drifts up
    /// slightly with frame size, and 42MP is where the machine already hurts.
    ///
    /// A mask changes nothing (37.8x unmasked vs 38.0x masked at 24MP): the scale space
    /// is built over the whole frame either way, and the mask only filters what is kept.
    ///
    /// This value is only the memory estimate. It used to double as the sole way to
    /// limit keypoint concurrency — the limiter divides the budget by it — so raising
    /// it to calm a large sequence also silently inflated every reservation, and
    /// correcting it to the real figure loosened concurrency. Use
    /// `maxConcurrentKeypointOps` to bound concurrency directly instead.
    public var keypointMemoryMultiplier: Int = 42

    /// What one keypoint op should reserve, as a multiple of the working frame, given the
    /// detection divisor.
    ///
    /// `keypointMemoryMultiplier` was measured entirely at full resolution, and until this
    /// existed nothing reduced it when detection ran on a smaller copy — so a half-res run
    /// reserved 42x for work that peaks near a quarter of that, and got the concurrency of
    /// a full-res run for no reason. That is pure lost throughput on exactly the setting
    /// someone reaches for when they are short of memory.
    ///
    /// Split rather than scaled whole, because only part of the peak is the detector. Of
    /// the measured 42x, ~38x is SIFT's scale space at a near-constant ~210 bytes per
    /// pixel of the image it is handed, which falls as `1/divisor²`; the remaining ~4x is
    /// the original frame, its gray copy and the mask, which do not shrink because the
    /// downscale happens after them.
    ///
    ///     divisor   scale space   fixed   total    independently measured
    ///     1.0            38         4      42      41.1x at 42MP
    ///     1.5            17         4      21      not yet measured
    ///     2.0           9.5         4      14      9.5-12x (two runs: 4.43x and 3.5x
    ///                                              reductions from 42x)
    ///
    /// The 2.0 row is deliberately the conservative end of those two measurements: 14
    /// over-reserves against both rather than splitting them, because under-reserving
    /// costs the machine while over-reserving only costs concurrency.
    public func effectiveKeypointMemoryMultiplier() -> Int {
        effectiveKeypointMemoryMultiplier(for: .sky)
    }

    /// Which detector a keypoint op runs: sky is SIFT, earth is AKAZE.
    public enum KeypointDetector: Sendable {
        case sky
        case earth
    }

    /// What one keypoint op should reserve, per detector *and* per path (the GPU port or
    /// OpenCV), as a multiple of the working frame.
    ///
    /// The GPU ports were measured for the first time on 2026-10-03, on a 36GB M5 Max, one
    /// `ia_find_features` per fresh process (`KeypointFootprintMeasurement`), at 33MP and
    /// 42MP. Whole-op peak as a multiple of the working frame, the two sizes agreeing to
    /// within 0.3x:
    ///
    ///                       divisor 1.0      1.5      2.0
    ///     sky   OpenCV        42.3          21.9     12.9
    ///     sky   GPU           53.9          29.4     17.2
    ///     earth OpenCV        28.0-28.7     16.3     10.9
    ///     earth GPU           38.5-38.8     20.9     13.8
    ///
    /// The GPU SIFT port costs ~30% MORE than OpenCV's, not less — its scale space lives in
    /// unified-memory buffers on top of what the CPU path holds. And `useGPUForSIFT`
    /// defaults to on wherever a GPU exists, so before this the default sky reservation
    /// (42x) was under what the default path peaked at (53.9x) at every divisor.
    ///
    /// Each path is modelled as `fixed + scaleSpace / divisor²` with `scaleSpace` scaled
    /// from `keypointMemoryMultiplier - 4` (the 38x of the CPU sky path at the default 42),
    /// fitted to the table above with ~5% headroom at full resolution and the divisor rows
    /// covered by the model's shape:
    ///
    ///     path          fixed  factor   at 42:  1.0   1.5   2.0   (against measured above)
    ///     sky   OpenCV    4     1.00           42    21    14
    ///     sky   GPU      12     1.16           57    32    24
    ///     earth OpenCV    7     0.61           31    18    13
    ///     earth GPU       8     0.87           42    23    17
    ///
    /// Earth on OpenCV reads lower than the shared 42 it was charged before, and the old
    /// comment's "earth costs about half" (18.7-20.5x, real frames) is not what this
    /// synthetic frame measured (28x); the higher figure is the one used, so it errs toward
    /// reserving too much.
    public func effectiveKeypointMemoryMultiplier(for detector: KeypointDetector) -> Int {
        let gpu: Bool
        let fixed: Int
        let factor: Double
        switch detector {
        case .sky:
            gpu = useGPUForSIFT && GPUCapability.hasFullAcceleration()
            fixed = gpu ? 12 : 4
            factor = gpu ? 1.16 : 1.0
        case .earth:
            gpu = useGPUForAKAZE && GPUCapability.hasFullAcceleration()
            fixed = gpu ? 8 : 7
            factor = gpu ? 0.87 : 0.61
        }
        let divisor = max(quantizedKeypointDivisor, 1.0)
        let scaleSpace = Double(max(keypointMemoryMultiplier - 4, 0)) * factor
        let scaled = Int((scaleSpace / (divisor * divisor)).rounded(.up))
        return max(fixed + scaled, 1)
    }

    /// Explicit cap on how many keypoint ops may run at once. 0 means "no explicit
    /// cap": the limit comes from the memory budget and
    /// `numberOfFramesToProcessConcurrently` alone.
    ///
    /// This is a cap, not an override — it can only lower the limit, never raise it
    /// above what the budget allows. Reach for this when you want to be more
    /// conservative than the budget math, instead of inflating
    /// `keypointMemoryMultiplier`, which distorts the accounting for every op.
    public var maxConcurrentKeypointOps: Int = 0

    /// Byte budget for the in-memory keypoint cache, in megabytes. 0 = unbounded.
    ///
    /// The cache deduplicates keypoint-file parsing across neighbouring HomographyOps,
    /// and it held strong references with no bound: one entry per frame per alignment
    /// type, so 2000 entries on a 1000-frame sequence. `alignmentMaxKeypoints` caps both
    /// sky and earth entries, but their size follows that setting and the descriptor type,
    /// so an entry-count limit would not bound the memory. Hence bytes.
    ///
    /// The access pattern is local: a HomographyOp reads only its own neighbours. So this
    /// only needs to cover roughly `numberOfFramesToProcessConcurrently x
    /// numberAlignedNeighborFrames` entries for the hit rate to stay high.
    public var keypointCacheMaxMB: Int = 1024

    /// Estimated peak memory of one merge op, and of one outlier op, as a multiple of
    /// the raw frame — NOT counting the sources of a merge inside the op that keeps
    /// them all in memory. Charge an op with `effectiveMergeMemoryMultiplier` /
    /// `effectiveOutlierMemoryMultiplier`, which add that back when it applies;
    /// nothing should use these two values directly.
    ///
    /// Either op can be the one that builds an aligned frame, which is why both share
    /// the resident term below. A streaming build warps or decodes one source at a
    /// time and spills it (`ia_align_and_median_merge`,
    /// `ia_median_merge_image_with_filenames`), so it peaks at the original, one
    /// source, one warp and the merge output no matter how many neighbours there are.
    /// Measured in a fresh process, one 9-source aligned merge at 42MP against a
    /// 241.3MiB raw frame: 727MB streaming (3.02x) versus 2178MB resident (9.02x).
    ///
    /// On top of that build, measured at 12MP with streaming forced on. These runs used
    /// `--num-concurrent-renders 2`, not 1 as MemoryProbe advises, because concurrency
    /// 1 stalls the keypoint phase. Two ops in flight means the reported deltas come in
    /// pairs — both ops of a pair are charged the same process growth — so what the
    /// pair figure has to fit inside is TWO reservations, not one:
    ///   - merge ops peaked at 3.0x per pair with `cleanMethod = .automatic` and 5.2x
    ///     with `.selective`, which also holds the original and an `ensure16Bits` clone
    ///     of the earth-aligned frame, against 12x for the pair at 6 each;
    ///   - outlier ops peaked at 11.5x per pair, typically 4.3x, against 18x for the
    ///     pair at 9 each. The blobber is the bulk of it. That is why the outlier figure
    ///     is now the larger of the two, where before both were pinned to the aligned
    ///     build.
    ///
    /// The blobber has since been measured directly — `FullFrameBlobber` in a fresh
    /// process, one frame, nothing else running — and it does not have a single peak.
    /// It has a floor plus a term in how many pixels are bright, because a
    /// `SortablePixel` is stored for every pixel above `minPixelIntensity` and for every
    /// pixel dim enough that its contrast falls under `startMinContrast`, which for the
    /// strong defaults (6000, 70) means everything above 1800. Blobber only, as a
    /// multiple of the working frame, at 24MP and again at 42MP:
    ///
    ///     bright pixels    24MP           42MP
    ///     none (floor)     183MB  1.3x    322MB  1.3x
    ///     0.001%           203MB  1.5x
    ///     0.01%            366MB  2.7x
    ///     0.1%             748MB  5.4x
    ///     1%               873MB  6.4x   1524MB  6.3x
    ///     15.7%            960MB  7.0x
    ///
    /// Add the original and the `[UInt16]` subtraction copy that the op holds across all
    /// of this and the process peak runs 2.7x at the floor to 8.7x at the top — against
    /// 9x. So 9 covers a realistically-aligned frame, where densities sit in the tenths
    /// of a percent, and it has very little left over for the rest of the op (the Hough
    /// connector, the trimmers, outlier group construction, the saves). Density is the
    /// variable to watch, not frame size: every ratio above is the same at 24MP and
    /// 42MP. The 15.7% row is an upper bound — it comes from subtracting an UNALIGNED
    /// neighbour, so every star that moved survives as residual.
    ///
    /// Two corrections to the walk-through above, which under-counted:
    ///   - the 8-bytes-per-pixel array is `PixelStatusTracker.pixelStatus`
    ///     (`[SortablePixel.Status]`, one slot per pixel, allocated up front). That is
    ///     the whole of the 1.3x floor, and it is the only part that does not depend on
    ///     the data.
    ///   - `[[SortablePixel?]]` is 24 bytes per pixel, not 8 (`SortablePixel` is 21
    ///     bytes, 24-byte stride, and the optional is free — it uses a spare
    ///     inhabitant). At 24MP that grid is 549MB, 4x on its own. It is NOT paid up
    ///     front, though: `Array(repeating: innerArray, count: width)` gives every
    ///     column a reference to one shared buffer, so a column only materializes its
    ///     4000 optionals when a pixel in it is stored. The cost is therefore per
    ///     touched column, and it saturates once outliers are spread across the frame —
    ///     which takes about 0.1% of pixels, hence the jump to 5.4x there.
    ///
    /// `tripodHeadWasMoving` used to add 8 warped horizon masks to an outlier op; the
    /// aligned merge no longer produces those at all, since its one caller discarded
    /// them.
    public var outlierMemoryMultiplier: Int = 9
    public var mergeMemoryMultiplier: Int = 6

    /// Estimated peak memory of one horizon op, as a multiple of the working frame.
    ///
    /// Was 2, and it was the only reservation real data caught short. Instrumenting a
    /// 24MP run (`--log-op-memory`), the first horizon op grew the process by 753MB
    /// against a 274MB charge — 5.5x, i.e. 274% of its reservation. Later horizon ops
    /// reported 84MB, but that is the footprint artifact described on `MemoryProbe`
    /// rather than cheaper work: both frames log the same detection path, and the second
    /// one is simply reusing pages the first had already faulted in.
    ///
    /// So the honest figure for the op that runs first — and one always does — is 5.5x.
    ///
    /// 7 rather than 6, which would have covered the measurement with only 8% to spare.
    /// Most of that 756MB is one-time process start-up — runtime and OpenCV
    /// initialisation, decision-tree loading, first touch of the loaded frame — rather
    /// than the horizon detector itself. That part is roughly constant, so expressing it
    /// as a multiple of the frame is the wrong shape for it: the same fixed cost reads as
    /// ~3x at 42MP and ~19x at 6MP. This value is therefore calibrated at 24MP and errs
    /// toward under-reserving below that, and a fixed component that varies with the
    /// machine and the build does not deserve a thin margin.
    ///
    /// Over-reserving is close to free here: at 7x even a 16GB machine admits 14
    /// concurrent horizon ops, so `numberOfFramesToProcessConcurrently` binds long before
    /// the budget does.
    ///
    /// That fresh-process measurement has since been done — `CombinedHorizonDetector`
    /// called directly, one detection per cold process. It confirms the "wrong shape"
    /// suspicion above, gives it a mechanism, and shows the multiplier is genuinely short
    /// below 24MP. First detection in a cold process:
    ///
    ///     frame  working  peak    xframe  % of 7x
    ///      6MP     34MB   424MB   12.3x    176%   <- under-reserved
    ///     12MP     69MB   633MB    9.2x    132%   <- under-reserved
    ///     24MP    137MB   723MB    5.3x     75%
    ///     42MP    241MB   966MB    4.0x     57%
    ///
    /// The cost barely moves with frame size — 424MB to 966MB while pixels grow 7x —
    /// because the detector does almost all its work at FIXED internal resolution:
    /// `Params.baseWorkingSize` is 512 for Otsu/DP/SIOX, and `rwMaxWorkingWidth` caps
    /// the Random Walker at 4096. Only loading and scaling the frame track its real
    /// size. Fitting the rows above: about 350MB of fixed detector workspace plus
    /// ~11MB per megapixel. A multiple of the frame cannot express that, which is why
    /// this reads as 4x where it was calibrated and 12.3x at 6MP.
    ///
    /// The start-up/work split, which the in-run numbers could not separate:
    ///   - genuinely one-time per process is only ~155MB (the footprint still held after
    ///     the first detection settles: 157, 153, 173 and 152MB at 6, 12, 24 and 42MP —
    ///     flat, as a runtime/OpenCV init cost should be).
    ///   - the rest is per-op transient, and it does NOT amortise across concurrent ops.
    ///     At 24MP, K cold detections at once peak at 723MB (K=1), 1295MB (K=2) and
    ///     2273MB (K=4) — about 150MB fixed plus 530-570MB for every op in flight. So
    ///     the per-op reservation is the right idea even though its unit is wrong.
    ///   - sequential ops in a warm process report +0 to +51MB, which is the `MemoryProbe`
    ///     artifact, not cheap work: each still produces a full mask, and still takes its
    ///     several seconds. Reading those as the steady-state cost would argue for
    ///     lowering this value, and the concurrent figures show that would be wrong.
    ///
    /// What this wants is a floor in bytes rather than a larger multiplier, which is what
    /// `horizonReservationFloorMB` below now supplies. Do not raise this multiplier to
    /// cover the small end: 12.3x would be needed at 6MP, and that same 12.3x at 42MP
    /// would reserve 2966MB against a measured 966MB.
    public var horizonMemoryMultiplier: Int = 7

    /// Floor, in megabytes, under which one horizon op's reservation must not fall.
    ///
    /// A horizon op's cost is mostly fixed, not per-pixel — see the measurements on
    /// `horizonMemoryMultiplier`. The detector runs Otsu/DP/SIOX at
    /// `CombinedHorizonDetector.Params.baseWorkingSize` (512) and caps the Random Walker
    /// at `rwMaxWorkingWidth` (4096), so shrinking the input frame barely shrinks the
    /// work: 424MB at 6MP against 966MB at 42MP, for 7x the pixels. Expressed as a
    /// multiple of the frame that inverts, and the multiplier is short exactly where the
    /// frame is small — 176% of its reservation at 6MP, 132% at 12MP, both measured.
    ///
    /// 900MB. The cost fits `~505MB + 11MB/MP`, and the floor only binds below ~17MP,
    /// where `horizonMemoryMultiplier` overtakes it — so the worst case it has to cover
    /// is that crossover, ~700MB, and 900 leaves ~29% for the machine-to-machine and
    /// build-to-build variance in the fixed part. It is deliberately under the 961MB that
    /// 7x already gives at 24MP, so this changes nothing at or above the size the
    /// multiplier was calibrated on.
    ///
    /// 0 disables the floor.
    public var horizonReservationFloorMB: Int = 900

    /// `horizonMemoryMultiplier`, raised if needed so the reservation clears
    /// `horizonReservationFloorMB`.
    ///
    /// A multiplier rather than a byte count because that is the only unit
    /// `AsyncOperation` takes, and keeping the floor here means every horizon op picks it
    /// up without each call site doing its own arithmetic. Rounds the floor UP to a whole
    /// multiple, so the reservation covers the floor rather than landing just under it.
    ///
    /// Applies to every horizon op, not just `HorizonDetectionOp`: the merge and
    /// refinement ops reach `loadOrCreateFinalHorizonMask`, which falls back to
    /// `loadOrCreateHorizonMask` — the detector — whenever there is no merged mask to
    /// load. Any of them can therefore be the one that pays this.
    public func effectiveHorizonMemoryMultiplier() -> Int {
        let working = workingFrameBytes
        // 0 means the frame size is not known yet, which already disables gating
        // entirely (reservation = 0 x anything). Do not invent a reservation here.
        guard working > 0, horizonReservationFloorMB > 0 else {
            return horizonMemoryMultiplier
        }
        let floorBytes = UInt64(horizonReservationFloorMB) * 1024 * 1024
        let floorMultiplier = (floorBytes + working - 1) / working   // round up
        return max(horizonMemoryMultiplier, Int(floorMultiplier))
    }

    /// What the one op that finds a static sequence's temporal horizon holds at its peak, as
    /// a multiple of `workingFrameBytes`: `TemporalHorizonDetector.concurrentDecodes`
    /// full-size frames, every sampled frame's shrunk copy, and a fixed allowance.
    ///
    /// Not a constant, because the shrunk copies are a fixed size and the frame is not: 48
    /// copies at 1600 px wide are 1.9 frames' worth of a 7952 px frame and 6.8 of a 4240 px
    /// one.  Never below `effectiveHorizonMemoryMultiplier`, which the op would get anyway.
    public func effectiveTemporalHorizonMemoryMultiplier() -> Int {
        let working = workingFrameBytes
        let floor = effectiveHorizonMemoryMultiplier()
        guard working > 0, imageWidth > 0 else { return floor }
        let shrink = min(1, Double(TemporalHorizonDetector.workingWidth) / Double(imageWidth))
        let bytes = Double(TemporalHorizonDetector.concurrentDecodes) * Double(working)
          + Double(max(0, temporalHorizonSampleCount)) * Double(working) * shrink * shrink
          + Double(TemporalHorizonDetector.fixedReservationMB) * 1024 * 1024
        return max(floor, Int((bytes / Double(working)).rounded(.up)))
    }

    // used by updatable log
    public var progressBarLength = 35

    public var previewWidth: Int = defaultPreviewWidth
    public var previewHeight: Int = defaultPreviewHeight

    // if set outlier groups that are not further than this from the bottom
    // of the image will be ingored
    public var ignoreLowerPixels: Int = 0

    // XXX try making these larger now that video plays better
    public static let defaultPreviewWidth: Int = 1617 // 1080p in 4/3 aspect ratio
    public static let defaultPreviewHeight: Int = 1080
    
    public var thumbnailWidth: Int = defaultThumbnailWidth
    public var thumbnailHeight: Int = defaultThumbnailHeight

    nonisolated(unsafe) public static var defaultThumbnailWidth: Int = 80
    nonisolated(unsafe) public static var defaultThumbnailHeight: Int = 60

    // how far away from an outlier group pixel do we keep painting?
    public static let defaultOutlierGroupPaintBorderPixels: Double = 8

    // how far away from an outlier group pixel do we paint fully?
    // the distance between here and defaultOutlierGroupPaintBorderPixels is blended
    public static let defaultOutlierGroupPaintBorderInnerWallPixels: Double = 2

    // how many pixels out from the edge of an outlier group to paint further
    // pixels less than distance will be painted over with a fade until
    // outlierGroupPaintBorderInnerWallPixels reached.
    public var outlierGroupPaintBorderPixels: Double = defaultOutlierGroupPaintBorderPixels

    // where the fade of the alpha on the border begins.
    // pixels closer than this are fully painted over
    public var outlierGroupPaintBorderInnerWallPixels: Double = defaultOutlierGroupPaintBorderInnerWallPixels

    // the frame rate of the incoming and outgoing video
    public var frameRate: FrameRate = .fps_30

    // the codec of the incoming and outgoing video
    public var codec: FFmpegCodec = .prores

    // the encoder to use to encode the resulting video
    public var encoder: FFmpegEncoder = .prores

    // the pixelformat of the incoming and outgoing video
    //
    // Has to be one the default encoder above can actually emit.  This was yuv422p14le, which
    // none of the four prores encoders supports — prores is a 10 bit codec, and only ffvhuff,
    // ffv1 and libopenjpeg take a 14 bit format.  yuv422p10le is what ProRes 422 really uses.
    //
    // The gui never showed the problem because RenderVideoSheetView substitutes
    // encoder.pixelFormats[0] whenever the config's format is missing from the encoder's list.
    // The daemon's export has no such guard: ExportHandlers passes this straight through as
    // `-pix_fmt`, so an export with untouched settings handed ffmpeg a combination it rejects.
    public var pixelFormat: FFmpegPixelFormat = .yuv422p10le

    // the muxer (container) of the incoming and outgoing video
    public var muxer: FFmpegMuxer = .mov

    // the size a rendered video is scaled to
    public var outputResolution: OutputResolution = .original

    // The user's answer to "render the video after processing?", so that a resumed sequence
    // does not have to ask again.  nil: never answered.  The settings chosen with a yes are
    // frameRate, codec, encoder, pixelFormat, muxer and outputResolution above.
    public var renderVideoAfterProcessing: Bool? = nil

    // did the incoming video have a sound track, for a render to put back?  It is kept beside the frames
    // (see AudioSidecar).  After `startVideoExtraction` this may be true for sound that is still being
    // kept, or that turns out not to be keepable, which a render then goes without.
    public var hasAudio: Bool = false

    // the video this sequence's frames were extracted from; nil for an image sequence the user brought.  What lets a
    // cleanup after a render (`RunCleanup`) tell frames star made from images it must never delete.
    public var sourceVideoPath: String? = nil

    // set once the intermediate data of a finished run was deleted after a render (`RunCleanup.markDeleted`): the temp working
    // files, and for a video source the extracted and output frames.  What lets a reopened sequence say what is gone and turn off
    // what needs it, instead of failing on missing files.
    public var intermediateDataDeleted: Bool = false

    // do horizon processing or not.
    // if not set, defaults to true
    public var horizonDetectionEnabled: Bool = true

    // true when the user has painted a reference horizon for a static sequence,
    // so FrameGraphBuilder can skip per-frame detection and merge operations.
    public var hasStaticReferenceHorizon: Bool = false

    // The frames the user chose to hand paint reference horizons on during the startup
    // questionnaire, and how far through that list they got.  Empty means there is no
    // unfinished selection: either it was never started, or it ran to the end and was
    // cleared.
    //
    // Recorded here, rather than only in the gui's view model, because the whole point is
    // to survive the session.  A sequence whose run was stopped part way through painting
    // used to re-open straight into processing, which then ran with only the horizons that
    // happened to be painted before the stop — the remaining frames silently fell back to
    // automatic detection, which is what the user had already declined.  See
    // ImageSequenceViewModel.resumeStartupHorizonSelectionIfUnfinished.
    public var startupHorizonFrameIndices: [Int] = []

    // Index into startupHorizonFrameIndices of the frame being painted when the session
    // ended.  Meaningless on its own; only read when the list above is non-empty.
    public var startupHorizonFramePosition: Int = 0

    // when true and tripodHeadWasMoving is set, frames that are within
    // referenceHorizonSmoothingMaxDistance of a user-defined reference horizon
    // frame have their computed horizon filtered against that reference to weed
    // out statistically implausible column values, before the result is saved as
    // the merged horizon.  Frames outside the distance window fall through to the
    // normal median-merge smoothing pass.
    public var useReferenceHorizonSmoothing: Bool = true

    // maximum frame distance (inclusive) from a user-defined reference horizon
    // within which reference-based smoothing is applied.
    public var referenceHorizonSmoothingMaxDistance: Int = 30

    // when true and tripodHeadWasMoving is set, refine per-pixel sky/ground classification
    // in a band around the horizon using brightness and Y-position evidence from the
    // nearest 1–2 user-defined reference horizon frames.
    public var useReferenceHorizonBrightnessRefinement: Bool = true

    // half-height of the per-pixel refinement band in pixels, measured from the widest
    // possible horizon Y bounds across the nearby reference frames.
    public var referenceHorizonBrightnessRefinementSearchRadius: Int = 100

    // number of buckets in the per-region intensity histograms used by the brightness
    // refinement step.  Higher values give finer intensity resolution at the cost of
    // sparser bucket counts when few reference pixels are available.
    public var referenceHorizonBrightnessRefinementHistogramBuckets: Int = 256

    // odd side length of the square neighbourhood used when sampling pixel colour/intensity
    // for reference-horizon statistics and per-pixel refinement.  For a given pixel the
    // neighbourhood average (excluding cross-boundary pixels in the stats pass) is used
    // instead of the single centre value, giving more stable colour estimates near the
    // horizon.  Must be a positive odd integer; even values are treated as the next lower
    // odd number (e.g. 4 → 3×3).  Set to 1 to use single-pixel sampling (legacy behaviour).
    public var referenceHorizonNeighborhoodSize: Int = 5

    // when true, a spike-removal pass runs on the per-column horizon Y after brightness
    // refinement, eliminating narrow upward protrusions (wind turbines, towers, etc.).
    public var horizonSpikeRemovalEnabled: Bool = true

    // maximum run of consecutive columns that qualifies as a spike (wider runs are
    // treated as legitimate terrain features and left unchanged).
    public var horizonSpikeMaxWidth: Int = 30

    // spike trigger threshold expressed as a fraction of image height.  A column whose
    // horizon Y is more than (fraction × imageHeight) pixels above the local median is
    // considered the top of a spike.
    public var horizonSpikeMaxDeviationFraction: Double = 0.02

    // half-width of the local-median window (in columns) used for spike detection.
    // A wider window is more robust: the spike value itself is a smaller fraction of
    // the median sample, so the median is less pulled toward the spike.
    public var horizonSpikeWindowHalf: Int = 300

    // use the combined+RW horizon detector (Otsu + DP + SIOX → median → Random Walker)?
    // when true, this replaces the legacy adaptive Otsu/DP search in loadOrCreateHorizonMask.
    // set to false to fall back to the previous adaptive search approach.
    public var useCombinedHorizonDetection: Bool = true

    // When true, a static sequence's horizon is found once, in the per-pixel median of
    // `temporalHorizonSampleCount` frames spread across the whole sequence, instead of by
    // detecting on every frame and voting.  The median keeps the terrain and drops the
    // stars, clouds and noise that make single night frames hard to read; see
    // `TemporalHorizonDetector` for the measured difference.  Moving sequences are not
    // affected.  Set to false to go back to the per-frame vote.
    public var useTemporalStaticHorizon: Bool = true

    // How many frames, sampled evenly from first to last, that median is taken over.
    // Fewer frames leave more of whatever moved slowest — a cloud bank that sat for an hour
    // — in the median; more cost a full-size decode each.
    public var temporalHorizonSampleCount: Int = 48

    // When true, the horizons a moving sequence's outlier subtraction and final composite
    // use come from `HorizonConsensus`: once the ground has been aligned, each frame's
    // horizon is the consensus of the horizons detected in the frames around it, carried
    // into it along the ground.  That corrects what a per-frame detection gets wrong for a
    // while — a cloud bank on the ridge measured 1.9% of the frame height off, 0.1% after.
    // Needs earth alignment, and stays out of a sequence with painted references.  Set to
    // false to composite with the merged masks.
    public var useHorizonConsensus: Bool = true

    // Removed: horizonStripWidth.  It sized the strips that `PixelatedImage.horizonMask`
    // used to Otsu-threshold separately; that step is the `splitIntoMatrix` call still
    // commented out in Horizon.swift, and since it went the whole bottom crop is
    // thresholded at once.  Nothing had read the value for some time, but it kept a
    // control in the gui and in star-desktop that did nothing.  Proto field 32 is
    // reserved.

    // should we use canny edge detection along with otsu for horizon detection?
    // or just otsu?  Defaults to true (use both)
    public var useCannyForHorizonDetection: Bool = true

    // min threshold for canny edge detection for finding horizons
    public var cannyMinThreshold: Double = 50

    // max threshold for canny edge detection for finding horizons
    public var cannyMaxThreshold: Double = 120

    // should canny edge detection use the L2 Gradient or edge gradient?
    // true is for the L2Gradient, which is the default
    public var cannyUseL2Gradient: Bool = true
    
    // How many frames the pipeline may work on at once.  Physical cores rather than the
    // logical count `ProcessInfo` reports: see `PhysicalCores`, which explains why the
    // hyperthreads are not worth counting here and why over-counting them costs RAM.
    //
    // Since the resource profile, this is Custom's "pipeline depth cap" and nothing else:
    // the other profiles size the queue from the machine (`Config.resources`). Old configs
    // keep the key, and it takes effect when they switch to Custom.
    public var numberOfFramesToProcessConcurrently: Int = PhysicalCores.count

    /// How much of this Mac star may use. See `ResourceProfile`, `Config.resources`.
    /// Defaults to Full, and so does every config that predates the setting.
    public var resourceProfile: ResourceProfile = .full

    /// In Full, let the resource governor add disk streams above Full's width while they
    /// keep buying throughput. It never goes below Full's own width, so it cannot be
    /// slower than fixed Full by construction. Ignored by the other profiles.
    public var resourceAutoTune: Bool = true

    /// The editable limits behind `.custom`; ignored by the other profiles.
    public var customResources: CustomResourceLimits = .fromFull
    
    // Removed: horizonVerticalShiftAmount.  It scooted the horizon mask up by a
    // hand-entered number of pixels before compositing the star-aligned sky over the
    // earth image, to hide the smeared ground the merge's warps land above the real
    // horizon.  One constant could not be right: measured on a 42MP west-facing
    // sequence the smear reached 7 to 33px depending on the column (the guess in use
    // was 8), and an east-facing camera needs none at all.  The composite now derives
    // the exact envelope from the same homographies the merge warped by — see
    // StarAlignedHorizonMask — so the knob had nothing left to do.  Proto field 37 is
    // reserved.

    // try to align earth on moving frames?
    // On by default.  This was off while ground alignment would apply whatever
    // homography RANSAC returned, including the garbage warps a dark or crushed
    // foreground produces.  The percentile stretch and the earth-only inlier
    // ratio guard in ImageAligner.cpp now throw those out instead, so a ground
    // that cannot be tracked drops out of the median merge rather than smearing
    // the frame — the same result this switch being off used to give, arrived
    // at per neighbour instead of per sequence.
    public var allowEarthAlignment: Bool = true

    // --- Adaptive horizon detection parameters ---

    // What size do we detect the horizon at?
    // Lower values are faster but less precise
    // expressed as [width, height] 
    public var horizonSearchSize: [Int] = [384, 384]

    // [min, max] bounds for the crop percentage search range.
    // Each value is a percentage (0-100) of the image height to ignore from the top.
    // The actual crop amounts tested are computed by dividing this range into
    // horizonSearchCropCount1 evenly spaced steps for the first pass, then
    // horizonSearchCropCount2 steps for a refined second pass around the first best.
    // An empty array disables adaptive search.
    public var horizonSearchCropBounds: [Double] = [10, 90]

    // Number of evenly spaced crop percentage values to test in the first pass.
    // The range defined by horizonSearchCropBounds is divided into this many steps.
    // e.g. bounds=[30,70] and count1=5 produces [30, 40, 50, 60, 70].
    public var horizonSearchCropCount1: Int = 16

    // Number of evenly spaced crop percentage values to test in the second
    // refinement pass. The second pass search area is centered on the first pass
    // best value and spans one first-pass step in each direction, divided into
    // this many steps.
    // e.g. if first pass step=10 and best=50, second pass searches [40..60]
    // divided into horizonSearchCropCount2 steps.
    public var horizonSearchCropCount2: Int = 24

    // After the first frame's horizon is detected, narrow the search area for
    // subsequent frames. This is the number of percentage points to add above
    // and below the previously detected best crop amount.
    // e.g. if best crop was 50 and this is 15, next frame searches [35, 50, 65].
    public var horizonSearchNarrowingRange: Double = 20

    // [min, max] range for the DP smoothness penalty (cost per pixel of vertical
    // displacement). Higher = smoother horizon line. Typical range: 0.5–5.0.
    // Set both values equal (and count=1) to use a single fixed value.
    public var dpHorizonSmoothnessLambdaRange: [Double] = [1, 2]

    // Number of evenly-spaced lambda values to test within the range above.
    // 1 = use only the min (or both equal) value. Higher = finer grid search.
    public var dpHorizonSmoothnessLambdaCount: Int = 4

    // [min, max] range for the Sobel vertical gradient weight in the DP cost.
    // Higher values make the path follow strong intensity transitions more.
    public var dpHorizonSobelWeightRange: [Double] = [0.2, 1.2]

    // Number of evenly-spaced Sobel weight values to test within the range above.
    public var dpHorizonSobelWeightCount: Int = 4

    // [min, max] range for the Canny edge presence weight in the DP cost.
    // Higher values make the path follow detected edges more.
    public var dpHorizonCannyWeightRange: [Double] = [0.2, 1.2]

    // Number of evenly-spaced Canny weight values to test within the range above.
    public var dpHorizonCannyWeightCount: Int = 4

    public var alignmentMaxKeypoints: Int = 2000
    public var alignmentWriteDebugImages: Bool = false
    /// Distance, in pixels below the horizon, over which the earth detection mask is
    /// ramped from 0 to 255 — and, as things stand, a knob with no effect.
    ///
    /// It does not do what its name says.  Nothing extends past the horizon: for earth,
    /// `ia_find_features` inverts the horizon mask and hands it to
    /// `createGradientMaskIntoSky`, which produces a mask that is 0 in the sky and ramps
    /// up across the first N pixels of ground.  Both consumers of that mask —
    /// `toGray8UWithMask`, which is a `cv::Mat::copyTo` with a mask, and the detection
    /// mask AKAZE filters keypoints against — treat any non-zero value as "keep", so the
    /// ramp is a binary mask with a boundary one pixel from where the un-ramped one
    /// would be.  Setting this to 0, 100 or 1000 selects the same ground.
    ///
    /// Left inert deliberately rather than made to match its name, because the name
    /// describes something measurably harmful.  Reaching past the horizon puts sky in
    /// the earth detection region, and sky is exactly what earth alignment must not
    /// lock onto.  It also costs twice: `toGray8UWithMask` sets the ground's contrast
    /// stretch from the brightest and darkest pixel inside the mask, so admitting lit
    /// sky compresses the real ground into a fraction of the 0-255 range on top of
    /// offering AKAZE strong sky features to prefer.  Seen for real, from a horizon mask
    /// that was wrong rather than from this setting: on a 33MP frame whose merged mask
    /// had a block of Milky Way misclassified as ground, 1056 of the 2000 retained earth
    /// keypoints piled into the eighth of the frame width holding that block, against
    /// 374 in the worst eighth with the mask corrected.
    ///
    /// The mirror of this on the sky side, `alignmentSkyHorizonExtension`, is real and
    /// does erode.
    public var alignmentGroundHorizonExtension: Int = 100

    /// Pulls the sky detection region AWAY from the horizon.  `ia_find_features` erodes
    /// the sky region of the horizon mask by this many pixels before detecting on it.
    ///
    /// What lives in that band is ground-locked, so a sky homography built on it is
    /// steered by the terrain instead of the stars.  `toGray8UWithMask` zeroes the frame
    /// outside the mask, which turns the horizon into a hard step from lit sky to black
    /// — a strong, perfectly repeatable edge — and `makeStarMask` then DILATES the
    /// bright-pixel mask by `alignmentBaseImageDilateSize`, growing the detection region
    /// back down across that step.  Thresholding does not save it: the sky just above a
    /// horizon is usually the brightest part of a night frame.
    ///
    /// How much this matters depends entirely on how many real stars compete with that
    /// edge, which is why it was measured on two sequences rather than restored on faith
    /// (2026-08-10, 4240x2832 frames, `alignmentBaseImageDilateSize` 20):
    ///
    /// - A normal starry frame barely notices.  Over 19 frames of `test_a7sii_10`, 2 of
    ///   38017 sky keypoints landed within 40px of the horizon and none on terrain;
    ///   per-neighbour deviations moved by <0.01 out of ~13.  SIFT's own contrast test
    ///   already avoids the bright low-contrast wash near a horizon.
    /// - A near-starless frame is dominated by it.  On the twilight frame of the
    ///   `03_21_2026-fx3-2` horizon fixture — bright cloud, no visible stars, lit
    ///   sagebrush — 145 of 323 keypoints (44.9%) sat ON the terrain and 88.5% within
    ///   40px of the horizon.  Every one of those 145 was within 20px of the horizon,
    ///   i.e. exactly the dilate radius, confirming the step edge as the mechanism.
    ///   At 40 that becomes 0% on terrain — and 351 keypoints rather than 323, because
    ///   dropping the brightest band also lets `toGray8UWithMask` stretch the real sky
    ///   over more of the 0-255 range.
    ///
    /// So it is close to free insurance: inert when the sky is rich, decisive when it is
    /// not.  40 is the value the ObjC++ aligner used before the C++ rewrite dropped it,
    /// and it is enough to clear a 20px dilate with margin.  80 also zeroes the 40px
    /// band but gives up more sky for no measured gain.  It is not a defence against a
    /// badly placed mask: with the horizon 100px too low, terrain keypoints survive at
    /// any setting, because the erosion has to exceed the error to reach past it.
    ///
    /// 0 disables it.  Sequences with no horizon are unaffected either way — the mask is
    /// then all-sky, and nothing is within reach of a ground pixel that does not exist.
    public var alignmentSkyHorizonExtension: Int = 40
    public var alignmentBaseImageDilateSize: Int = 20
    public var alignmentBaseImageThresholdValue: Int = 100

    /// Divide each frame's dimensions by this before detecting keypoints on it.
    /// 1.0 detects at full resolution, 2.0 on a half-size copy, 1.5 on a two-thirds copy.
    ///
    /// Replaces the `alignmentHalfResolutionKeypoints` bool, which only offered 1.0 and
    /// 2.0 and left no way to sit between them. Old configs carrying that key still
    /// load: see `init(from:)`, which maps true to 2.0.
    ///
    /// Detection cost and peak memory both scale with the PIXEL COUNT handed to the
    /// detector, so with the area term they fall as `1/divisor²` — 4x at 2.0 but 2.25x
    /// at 1.5. SIFT's scale space is a near-constant ~210 bytes per pixel of the image
    /// it is given, measured at 38.4x the raw frame at 42MP, which is what
    /// `effectiveKeypointMemoryMultiplier()` scales.
    ///
    /// What you trade for it is alignment precision, and the mechanism is worth being
    /// precise about because it is not resampling: keypoints never touch output pixels,
    /// they only produce the homography. Detecting on a smaller copy makes keypoint
    /// LOCALISATION coarser — SIFT's subpixel refinement happens at detection scale, so
    /// its error is multiplied by the divisor on the way back to full-frame coordinates.
    /// A slightly wrong homography warps each neighbour slightly wrong, and the median
    /// merge then averages stars that are a fraction of a pixel apart, which reads as
    /// softness in the final frame. Observed at 2.0 on a 42MP sequence, side by side
    /// against 1.0. The error should fall roughly linearly with the divisor, which is
    /// the whole reason for allowing values between 1.0 and 2.0.
    ///
    /// Below 1.0 is meaningless and is clamped, not honoured — see
    /// `keypointDetectionScale`. The C++ takes a scale rather than a divisor and treats
    /// anything >= 1.0 as full resolution silently, so an unclamped divisor under 1.0
    /// would detect at full size while the cache filename claimed otherwise.
    ///
    /// Feature files are keyed by this value (see `keypointFilename`), because a
    /// descriptor describes the patch at the resolution it was computed at and sets from
    /// two different divisors must never be matched against each other.
    public var alignmentKeypointDetectionDivisor: Double = 1.0

    /// Whether `alignmentKeypointDetectionDivisor` has been decided for this sequence,
    /// and so must not be decided again.
    ///
    /// False only on a config nobody has run yet. `set(imageInfo:)` resolves the divisor
    /// the first time a frame size is known and sets this, and every surface that lets a
    /// value in — the cli flag, the daemon's protobuf, the macOS settings, a config.json
    /// that already carries one — sets it too. So it separates "1.0 because that is the
    /// inline default" from "1.0 because that is the answer", which is the whole
    /// distinction `resolveAutomaticKeypointDivisor` turns on.
    ///
    /// It also keeps a resume stable. Feature files are keyed by divisor
    /// (`keypointFilename`), so a sequence that changed divisors between runs would find
    /// none of its cached keypoints and redetect every frame — and worse, a half-finished
    /// run's alignment would be built from two incompatible descriptor sets. Once the
    /// first run persists the decision, later runs read it back rather than re-deriving
    /// it from a machine that may now have different memory free.
    public var keypointDivisorWasChosen: Bool = false

    /// The fraction of full resolution to hand the detector, which is what the C++ wants.
    ///
    /// One conversion site for the whole pipeline, and it clamps rather than trusting the
    /// caller: every surface that can set the divisor (the CLI, the macOS settings, the
    /// protobuf wire, a hand-edited config.json) can put a nonsense value in, and the
    /// Kotlin client's `DoubleField` has no min/max at all. `ia_find_features` would
    /// accept a scale >= 1.0 without complaint and detect at full size.
    public var keypointDetectionScale: Double {
        guard alignmentKeypointDetectionDivisor > 1.0 else { return 1.0 }
        return 1.0 / alignmentKeypointDetectionDivisor
    }

    /// The divisor rounded to the precision the cache filename encodes, so that the value
    /// deciding the work and the value naming the file cannot disagree.
    ///
    /// Two decimals: enough for the 1.5 and 1.25 cases worth trying, and it keeps float
    /// drift out of a filename. Without quantising, a divisor that arrived as
    /// 1.4999999999999998 would write a feature file no later run could find.
    public var quantizedKeypointDivisor: Double {
        guard alignmentKeypointDetectionDivisor > 1.0 else { return 1.0 }
        return (alignmentKeypointDetectionDivisor * 100).rounded() / 100
    }

    /// Above this many bytes of would-be-resident sources, a median merge streams
    /// from scratch files instead of holding every frame in memory.
    ///
    /// The merge needs all N values for a pixel at once, so the naive form holds
    /// N whole frames. Streaming puts each source into a raw scratch file under
    /// `tempOutputPath` as it is produced or decoded, then reads back a band of rows
    /// at a time, which bounds peak memory to a few hundred MB. The output is
    /// bit-identical; the cost is writing and re-reading each source once.
    ///
    /// This governs both merges that matter:
    ///   - the static-earth merge, base + `numberStaticNeighborFrames` (16) decoded
    ///     from disk, 17x the frame — 4102MB at 42MP;
    ///   - the star-aligned build, base + `numberAlignedNeighborFrames` (8) warps,
    ///     9x the frame — 2172MB at 42MP, measured 2178MB resident against 728MB
    ///     streaming.
    ///
    /// Was 2048, which at 16-bit RGB streams the static merge above 21MP and the
    /// aligned build above 40MP. At 42MP that put the aligned build 124MB — 6% — over
    /// the line, so every merge of either kind in a 42MP run streamed on a near miss.
    ///
    /// The trade was measured per merge, in a fresh process, where it looks free.
    /// Measured end to end it is not. Controlled A/B on 20 frames at 42MP, identical
    /// config but for this value:
    ///
    ///     frame concurrency    resident    streaming    peak RSS resident/streaming
    ///     6                        339s         681s              41.4 / 41.0 GB
    ///     36 (the default)         420s         773s              70.5 / 70.3 GB
    ///
    /// 1.8-2.0x faster for no peak memory at all, 20 of 20 output frames bit-identical
    /// in both arms. (The concurrency-6 pair ran back to back and is the controlled
    /// one; the 36 pair confirms it holds at the shipped default and that peak RSS
    /// does not move.)
    ///
    /// Streaming saved nothing because the peak of a run is set by the keypoint phase
    /// — concurrent full-res SIFT, ~7GB an op — which has finished before the first
    /// merge starts. What it bought instead was ~79GB of extra scratch traffic, which
    /// is the whole of the second column. It would still earn its keep where the
    /// merge really is the peak: `alignmentHalfResolutionKeypoints` cuts the keypoint
    /// peak ~3.5x, and then a 4GB merge can be the largest thing in the run.
    ///
    /// 8192 holds a 17-source static merge resident up to 84MP, and a 9-source aligned
    /// build up to 159MP — so it clears every current full-frame sensor, 61MP included
    /// (17 x 345MB = 5858MB). Above that, or with `numberStaticNeighborFrames` raised
    /// (the crossover moves inversely with the source count), streaming engages again,
    /// which is what it is for. Set to 0 to always keep everything resident.
    ///
    /// A fixed megabyte figure is still the wrong shape for "too big to hold" — that
    /// depends on the machine, not the frame. Making it relative to physical memory
    /// needs an "auto" sentinel, and 0 is already taken by "never stream", so it would
    /// have to widen the wire field and both settings UIs. Left as a follow-up.
    ///
    /// The per-op memory estimates follow this: see `mergeStreams(sourceCount:)` and
    /// `residentBuildExtraMultiplier`, which apply the same test so a reservation
    /// cannot describe the path not taken. Raising this therefore raises what a merge
    /// op reserves — at 42MP from 6x to 21x the frame — and the budget converts that
    /// into fewer concurrent merges on its own. No multiplier needs to change with it.
    public var mergeStreamingThresholdMB: Int = 8192

    /// How many of a merge's sources are decoded — and, for an aligned merge, warped —
    /// at the same time, on the path that holds them all resident anyway.
    ///
    /// Defaults to 1, the one-at-a-time loop, because raising it did not make a full run
    /// faster on the machine it was measured on. It is here because it plainly speeds up
    /// a merge in isolation, and because whether that reaches the wall clock depends on
    /// something this machine cannot show.
    ///
    /// One 42MP 8-neighbour merge, load and warp only, nothing else running, best of two
    /// runs each:
    ///
    ///     workers   wall           core-seconds   peak RSS
    ///     1         12.2 - 13.9s   45.7 - 47.1    2.13 GB
    ///     2         10.3 - 10.6s   35.0 - 38.8    2.36 GB
    ///     4          7.7 -  9.6s   29.6 - 32.8    2.83 GB
    ///     6          8.2 -  9.6s   29.3 - 30.1    3.07 GB
    ///     8          6.4 - 12.2s   36.5 - 42.6    3.78 GB
    ///
    /// So a merge on its own goes about 1.5x faster at 4, and past 6 the workers only
    /// compete with `warpPerspective`, which is already internally parallel — measured
    /// 15x to 19x on 36 threads for one call.
    ///
    /// End to end it vanished. Two alternating pairs of 20-frame 42MP runs through the
    /// release cli, concurrency 4 against 1: wall 298 and 332s against 332 and 287s,
    /// CPU 1468 and 1194 core-seconds against 1240 and 1247. Four made no difference to
    /// the wall clock and cost a little more CPU on average, with much more variance. A
    /// 19-frame 6.8MP run showed the same nothing. The reason is that a run is already
    /// keeping the machine busy with other frames' ops, so there is no idle capacity for
    /// the extra workers to take — the concurrency the merges were missing was already
    /// coming from `numberOfFramesToProcessConcurrently`.
    ///
    /// That is a fact about a 36-thread, 128GB machine running many frames at once. Where
    /// frame concurrency is low — a smaller machine, where the memory budget admits one
    /// or two frames, or an explicitly serialised run — the cores a merge cannot use are
    /// real, and this is what spends them. Raising it there is worth measuring.
    ///
    /// This does not change what a merge produces. The kernel sorts each pixel's samples
    /// before it uses them, so which source arrived first never reaches the answer, and
    /// the sources are collected in file order regardless. Byte-identical output was
    /// confirmed at 1 and 4 on full runs at both 42MP and 6.8MP. What it does change is
    /// what a merge costs, which `concurrentLoadExtraMultiplier` charges for — so raising
    /// this buys fewer concurrent merges, and that trade is the reason it is not on by
    /// default.
    ///
    /// The streaming path ignores this and stays serial. Holding one source at a time is
    /// the whole reason it exists, and workers in flight would each hold one.
    public var mergeLoadConcurrency: Int = 1

    /// How many seed blobs `LinearBlobConnector` builds neighbour clouds for at once.
    /// Each cloud can be most of a dense frame, so the old one-child-per-seed fan-out
    /// (up to 400) held them all at the same time. The result does not depend on this.
    public var linearConnectorSeedConcurrency: Int = 4

    /// How many neighbour-of-neighbour steps `LinearBlobConnector` follows from a seed when it
    /// gathers the blobs to fit a line through. The full closure was most of the frame in a
    /// dense field and was rebuilt for every seed (BUG-003: tens of minutes, a hundred thousand
    /// seconds of system time on a dense 19-frame sequence). 0 or less means unlimited, the
    /// old behaviour. Changing it changes which blobs get connected, so the decision-tree
    /// `.linear*` features can shift; treat it as an output-affecting setting.
    public var linearConnectorNeighborHops: Int = 2

    public var imageWidth: Int = 0
    public var imageHeight: Int = 0
    public var imageBytesPerPixel: Int = 0
    public var imageBitsPerComponent: Int = 0
    public var fileExtension: String = "tiff"
    
    // threshold used for throwing out bad pixels before replacing with them
    // good vs
    public var pixelThreshold: Double = 1.2

    /// Keep fast-moving clouds intact in the star aligned merge. Off by default.
    ///
    /// The merge warps the neighbouring frames onto the base with their *star*
    /// homographies and takes, per pixel and per channel, a sigma-clipped median of the
    /// nine. A cloud drifts against the stars (20-80px a frame on the dusk sequence this
    /// was measured on), so the window holds each cloud at nine places and every pixel
    /// takes its cloud from a different moment: banded copies of the cloud's edges that
    /// creep from frame to frame, and colour speckle where R, G and B come from
    /// different frames. Automatic mode's sky is that merge, and selective mode's
    /// subtraction reference is too, so this reaches both.
    ///
    /// On, a second stage follows the merge. It measures how the cloud moves relative to
    /// the stars (tile cross-correlation of star-free low-pass luma), merges the
    /// neighbours again aligned to the cloud, and blends that merge in wherever it
    /// explains the frame better than the star merge, with the stars put back from the
    /// star merge. Trails stay single-frame outliers in the cloud-aligned stack, so they
    /// are still removed. Where there is no moving cloud the result is the star merge
    /// byte for byte.
    ///
    /// Applies to the star aligned merge only, and only in the sky the merge can be trusted
    /// in: the horizon mask intersected with itself warped by each neighbour's homography
    /// (what `StarAlignedHorizonMask` computes for the composite), pulled in by 96px. The
    /// ground comes from the earth merge, and a cloud within ~100px of the horizon is left
    /// as the star merge makes it.
    ///
    /// Measured on the 12MP dusk sequence fx3-1 (fast cirrus, 20-90px a frame), frames
    /// 6-95: the band-passed correlation of the merged cloud with the exposed frame's own
    /// goes from 0.60 to 0.97 (worst frame 0.93), stars inside the cloud keep 100% of
    /// their amplitude (median; 98% of them above 80%), and a faint satellite crossing from
    /// clear sky into cloud is still removed (+0.26 pixel sigma on the line, against +2.69
    /// in the frame and +0.18 today).
    ///
    /// Cost: the stage looks for moving cloud first and stops at once when there is none,
    /// so a clear frame pays about 0.6 CPU-seconds (a 12MP frame's whole run costs ~50) and
    /// its output is the star merge byte for byte. A frame with cloud runs the whole stage,
    /// about 25-35 CPU-seconds at 12MP: +51%, +57% and +59% of the run's CPU over fx3-1
    /// frames 1-100 in three runs (identical runs differ by ~10% on that machine), and 16-30%
    /// more wall clock on 18 concurrent frames. Peak memory per merge op did not
    /// move at 12MP (see `residentBuildExtraMultiplier`). Off by default because it is new
    /// and the user has not yet watched it on their own footage. Every client can turn it on:
    /// `--cloud-aware-merge` in the cli, "Cloud-Aware Merge" in the macOS gui's settings, and
    /// "Cloud-aware merge" under Merge Settings in the desktop client's settings sheet (the
    /// daemon carries it as `cloud_aware_merge`).
    ///
    /// Changing it discards the star aligned merges and everything made from them — the
    /// outliers and the output — but keeps the homographies, the horizon consensus and the
    /// earth aligned merges: `ArtifactInputs` records it under the `alignedMerge` stage,
    /// which comes after all three.
    public var cloudAwareMerge: Bool = false

    /// In automatic mode, merge only the rows of the earth aligned image the final composite reads.
    ///
    /// The final frame blends the star aligned (sky) image and the earth aligned image through
    /// the feathered horizon mask, and where that mask is 255 — everything above the horizon and
    /// its feather — the earth pixel is multiplied by zero.  So the earth merge is needed from the
    /// first row that holds any mask value below 255, to the bottom, and on a typical frame that is
    /// about a quarter of it.  The rows merged are exactly the rows the whole merge gives, so the
    /// final frames are byte for byte the same either way; what differs is the earth aligned
    /// image's preview, which above that row shows the original frame rather than a merge nobody
    /// reads.  Only the automatic clean method and only the CPU path with the exact warp use it
    /// (the outlier methods read the aligned images themselves, and a GUI request to view one
    /// always gets the whole merge), for the moving camera's aligned earth merge and the static
    /// camera's median of its sources alike (whose composite mask, the final horizon mask and the
    /// merged one respectively, is known before the merge); everywhere else this changes nothing.
    /// Not part of
    /// `ArtifactInputs` for the same reason: the outputs are identical.
    public var bandLimitedEarthMerge: Bool = true

    mutating public func set(videoInfo: VideoInfo) {
        self.frameRate = videoInfo.frameRate
        self.codec = videoInfo.codec
        self.encoder = videoInfo.encoder ?? .prores
        self.pixelFormat = videoInfo.pixelFormat
        self.muxer = videoInfo.muxer
        self.hasAudio = videoInfo.hasAudio
        // only a description read from a video names one; render settings made up later do not clear it
        if let sourcePath = videoInfo.sourcePath { self.sourceVideoPath = sourcePath }
    }

    mutating public func set(imageInfo: ImageInfo) {
        self.imageWidth = imageInfo.imageWidth
        self.imageHeight = imageInfo.imageHeight
        self.imageBytesPerPixel = imageInfo.imageBytesPerPixel
        self.imageBitsPerComponent = imageInfo.imageBitsPerComponent
        self.fileExtension = imageInfo.fileExtension

        // The first point at which there is a resolution to judge, and the only one every
        // client goes through — cli, daemon, gui and the test harness all call this
        // before anything reads the config. FrameGraphBuilder refuses to build without
        // it, so there is no path that reaches keypoint detection having skipped this.
        resolveAutomaticKeypointDivisor()
        logGPUAccelerationStatus()
    }

    /// Say, once per run, whether the alignment/merge kernels will actually run on the
    /// GPU. `useGPUForMerge` alone cannot answer that: a machine with no supported GPU
    /// (or a non-macOS build, until another backend lands — see `GPUCapability`) runs
    /// the CPU path regardless of this setting, and a user reading only "GPU
    /// acceleration: on" in their own settings would have no way to know that. Logged
    /// from `set(imageInfo:)` for the same reason `resolveAutomaticKeypointDivisor` is:
    /// every client passes through there before anything else touches the config.
    private func logGPUAccelerationStatus() {
        guard useGPUForMerge else {
            Log.i("GPU acceleration for the alignment/merge step is off; using the CPU path.")
            return
        }
        if let device = GPUCapability.deviceName() {
            Log.i("GPU acceleration for the alignment/merge step is on (\(device)).")
        } else {
            Log.i("GPU acceleration for the alignment/merge step is on but no supported GPU "
                  + "was found; using the CPU path.")
        }
    }

    /// Pick the keypoint divisor for this sequence, if nobody has picked one.
    ///
    /// The policy is `keypointDivisorAdvice`, which is not a new heuristic: it asks
    /// whether the memory budget or the core count is what limits keypoint concurrency at
    /// full resolution. Below that crossover a divisor buys a little per-op speed and no
    /// concurrency, so full resolution stays the answer and nothing changes. At or above
    /// it the budget is binding and the machine sits waiting on RAM with cores idle — on
    /// a 128GB 18-core iMac Pro, 42MP frames fit 10 keypoint ops where 18 would run.
    ///
    /// `recommendedReducedKeypointDivisor` (1.5) rather than 2: 1.5 recovers 2.25x of the
    /// 4x that 2 does, and at 42MP 1.5 was indistinguishable from full resolution side by
    /// side while 2 was visibly softer. See that constant, and
    /// `alignmentKeypointDetectionDivisor` for why softness is what a coarser divisor
    /// costs.
    ///
    /// This is what the macOS startup prompt already did in
    /// `KeypointDivisorStartupView.applyAdviceOnce`. Moving it here is what gives the cli
    /// and the daemon the same default; the prompt still runs, still shows the value and
    /// still lets it be changed before the run starts, it just no longer finds anything
    /// to apply.
    ///
    /// `physicalMemory` is a parameter so tests can ask about a machine they are not
    /// running on; nothing in the pipeline passes it.
    mutating public func resolveAutomaticKeypointDivisor(
      physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        guard !keypointDivisorWasChosen else { return }
        // nil means set(imageInfo:) has not run and there is nothing to judge. Leave the
        // decision open rather than settling it on no evidence.
        guard let advice = keypointDivisorAdvice(physicalMemory: physicalMemory) else { return }

        keypointDivisorWasChosen = true
        guard advice.reduceRecommended else { return }
        alignmentKeypointDetectionDivisor = advice.recommendedDivisor

        // Said out loud, because on the cli this is the only place it is said at all —
        // there is no prompt, and a run that quietly detected at two thirds when the user
        // expected full resolution would be indistinguishable from a bug.
        let mp = { (pixels: Int) in String(format: "%.1f", Double(pixels) / 1_000_000) }
        // Appended a piece at a time: as one `+` chain this is more than the Swift 6.4 type
        // checker will solve in time, and the build fails on it outright.
        var message = "frames are \(mp(advice.imagePixels))MP against a "
        message += "\(mp(advice.thresholdPixels))MP full resolution limit on this machine "
        message += "(\(advice.fullResolutionConcurrency) of \(advice.frameConcurrency) "
        message += "keypoint ops fit), defaulting the keypoint divisor to "
        message += "\(advice.recommendedDivisor). Pass --keypoint-divisor 1 for full "
        message += "resolution."
        Log.i(message)
    }

    /// Decode a config.json, tolerating keys it does not contain.
    ///
    /// This cannot be left to the synthesized `Decodable` conformance, which requires every
    /// key to be present and ignores inline default values entirely: a
    /// `struct S: Codable { var a: Int = 5 }` still throws `keyNotFound` when handed `{}`
    /// (verified on Swift 6.2). Since a config.json written by an older star lacks whatever
    /// has been added since, the synthesized decoder would fail every such resume outright
    /// rather than default the missing fields. Hence the hand-written pass.
    ///
    /// The invariant, and the whole hazard of writing it by hand: **encoding is synthesized,
    /// so every stored property is written — therefore every stored property must be read
    /// back here.** A property added to the struct and not added below round-trips to its
    /// default, which then gets persisted over the real value by the next
    /// `ConfigManager.save()`. That had happened to 16 of 93 properties, `finalOutputDir`
    /// among them. `ConfigRoundTripTests` enumerates the properties with `Mirror` and fails
    /// on any that does not survive an encode/decode, so a missed one is a test failure
    /// rather than a silently reverted setting.
    /// Keys that no longer exist as stored properties but still appear in config.json
    /// files written by older versions.
    ///
    /// `CodingKeys` is synthesized from the stored property names, so a renamed property
    /// takes its old JSON key with it and there is no case left to read the old name
    /// through. Rather than hand-write all 93 cases to keep one alias, the legacy names
    /// live here and get their own container off the same decoder.
    private enum LegacyCodingKeys: String, CodingKey {
        /// Replaced by `alignmentKeypointDetectionDivisor`; true meant a divisor of 2.0.
        case alignmentHalfResolutionKeypoints
        /// Replaced by `useGPUForMerge` when the flag was renamed so it could not be
        /// misread as a single GPU-for-everything switch.
        case useGPU
    }

    /// `JSONDecoder.userInfo` key whose value, a `[String: String]`, replaces the process environment
    /// for the decode (tests only).
    static let environmentUserInfoKey = CodingUserInfoKey(rawValue: "star.environment")!

    public init(from decoder: Decoder) throws {
        // start with all your initializer defaults
        self = Config()

        let c = try decoder.container(keyedBy: CodingKeys.self)
        
        self.pixelThreshold = try c.decodeIfPresent(Double.self, forKey: .pixelThreshold) ?? self.pixelThreshold
        self.cloudAwareMerge = try c.decodeIfPresent(Bool.self, forKey: .cloudAwareMerge) ?? self.cloudAwareMerge
        self.bandLimitedEarthMerge = try c.decodeIfPresent(Bool.self, forKey: .bandLimitedEarthMerge) ?? self.bandLimitedEarthMerge
        self.tempOutputPath = try c.decodeIfPresent(String.self, forKey: .tempOutputPath) ?? self.tempOutputPath
        self.outputPath = try c.decodeIfPresent(String.self, forKey: .outputPath) ?? self.outputPath
        self.cleanMethod = try c.decodeIfPresent(CleanMethod.self, forKey: .cleanMethod) ?? self.cleanMethod
        self.pixelReplacementOverrides = try c.decodeIfPresent([Int:CleanMethod].self, forKey: .pixelReplacementOverrides) ?? self.pixelReplacementOverrides
        self.staticNeighborFrameOverrides = try c.decodeIfPresent([Int:Int].self, forKey: .staticNeighborFrameOverrides) ?? self.staticNeighborFrameOverrides
        self.alignedNeighborFrameOverrides = try c.decodeIfPresent([Int:Int].self, forKey: .alignedNeighborFrameOverrides) ?? self.alignedNeighborFrameOverrides        
        self.detectionType = try c.decodeIfPresent(DetectionType.self, forKey: .detectionType) ?? self.detectionType
        self.tripodHeadWasMoving = try c.decodeIfPresent(Bool.self, forKey: .tripodHeadWasMoving) ?? self.tripodHeadWasMoving

        self.imageSequenceDirname = try c.decodeIfPresent(String.self, forKey: .imageSequenceDirname) ?? self.imageSequenceDirname
        self.imageSequencePath = try c.decodeIfPresent(String.self, forKey: .imageSequencePath) ?? self.imageSequencePath

        self.writeOutlierGroupFiles = try c.decodeIfPresent(Bool.self, forKey: .writeOutlierGroupFiles) ?? self.writeOutlierGroupFiles
        self.writeOutlierClassificationValues = try c.decodeIfPresent(Bool.self, forKey: .writeOutlierClassificationValues) ?? self.writeOutlierClassificationValues
        self.writeFramePreviewFiles = try c.decodeIfPresent(Bool.self, forKey: .writeFramePreviewFiles) ?? self.writeFramePreviewFiles
        self.writeFrameProcessedPreviewFiles = try c.decodeIfPresent(Bool.self, forKey: .writeFrameProcessedPreviewFiles) ?? self.writeFrameProcessedPreviewFiles
        self.writeFrameThumbnailFiles = try c.decodeIfPresent(Bool.self, forKey: .writeFrameThumbnailFiles) ?? self.writeFrameThumbnailFiles
        self.writeOutputFiles = try c.decodeIfPresent(Bool.self, forKey: .writeOutputFiles) ?? self.writeOutputFiles
        self.outputJPEGQuality = try c.decodeIfPresent(Int.self, forKey: .outputJPEGQuality)
        self.reprocessOnSettingsChange = try c.decodeIfPresent(Bool.self, forKey: .reprocessOnSettingsChange) ?? self.reprocessOnSettingsChange
        if let value = try c.decodeIfPresent(Bool.self, forKey: .useGPUForMerge) {
            self.useGPUForMerge = value
        } else if let legacy = try? decoder.container(keyedBy: LegacyCodingKeys.self)
                    .decodeIfPresent(Bool.self, forKey: .useGPU) {
            // Pre-rename config.json still has the old key; see `LegacyCodingKeys.useGPU`.
            self.useGPUForMerge = legacy
        }
        // STAR_USE_GPU_FOR_MERGE=0 wins over config.json; `userInfo` lets tests supply the environment.
        let environment = decoder.userInfo[Config.environmentUserInfoKey] as? [String: String]
            ?? ProcessInfo.processInfo.environment
        if GPUCapability.mergeForcedOff(environment: environment) { self.useGPUForMerge = false }
        self.useGPUForSIFT = try c.decodeIfPresent(Bool.self, forKey: .useGPUForSIFT) ?? self.useGPUForSIFT
        self.useGPUForAKAZE = try c.decodeIfPresent(Bool.self, forKey: .useGPUForAKAZE) ?? self.useGPUForAKAZE

        self.ignoreLowerPixels = try c.decodeIfPresent(Int.self, forKey: .ignoreLowerPixels) ?? self.ignoreLowerPixels

        self.frameRate = try c.decodeIfPresent(FrameRate.self, forKey: .frameRate) ?? self.frameRate
        let repairedFrameRate = self.frameRate.repairingDroppedDenominator
        if repairedFrameRate != self.frameRate {
            Log.w("the config's frame rate of \(self.frameRate.rawString) fps lost its /1001 on import; using \(repairedFrameRate.rawString)")
            self.frameRate = repairedFrameRate
        }
        // These four are names from the tables of the ffmpeg star shipped when the config was
        // written, and a later ffmpeg can lack one: a config saved with the previous build can
        // say libaom-av1, which the current one does not have.  A config that cannot be read
        // for that reason is worse than one that renders with the default settings, and an
        // encoder from one codec next to a different codec is no use either, so if any of the
        // four is not a name the tables know, all four stay at the defaults.
        let savedCodec = try? c.decodeIfPresent(FFmpegCodec.self, forKey: .codec)
        let savedEncoder = try? c.decodeIfPresent(FFmpegEncoder.self, forKey: .encoder)
        let savedPixelFormat = try? c.decodeIfPresent(FFmpegPixelFormat.self, forKey: .pixelFormat)
        let savedMuxer = try? c.decodeIfPresent(FFmpegMuxer.self, forKey: .muxer)
        // (separate statements: Swift 6.4 will not type-check one long boolean expression here)
        var videoSettingsAreReadable = true
        if c.contains(.codec) && savedCodec == nil { videoSettingsAreReadable = false }
        if c.contains(.encoder) && savedEncoder == nil { videoSettingsAreReadable = false }
        if c.contains(.pixelFormat) && savedPixelFormat == nil { videoSettingsAreReadable = false }
        if c.contains(.muxer) && savedMuxer == nil { videoSettingsAreReadable = false }
        if videoSettingsAreReadable {
            self.codec = savedCodec ?? self.codec
            self.encoder = savedEncoder ?? self.encoder
            self.pixelFormat = savedPixelFormat ?? self.pixelFormat
            self.muxer = savedMuxer ?? self.muxer
        } else {
            Log.w("the config names a video codec, encoder, pixel format or container this build does not know; using the default video settings")
        }
        // a size this build does not know is no reason to refuse the whole config
        self.outputResolution = (try? c.decodeIfPresent(OutputResolution.self, forKey: .outputResolution)) ?? self.outputResolution
        self.renderVideoAfterProcessing = try c.decodeIfPresent(Bool.self, forKey: .renderVideoAfterProcessing)
        self.hasAudio = try c.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? self.hasAudio
        self.sourceVideoPath = try c.decodeIfPresent(String.self, forKey: .sourceVideoPath)
        self.intermediateDataDeleted = try c.decodeIfPresent(Bool.self, forKey: .intermediateDataDeleted) ?? self.intermediateDataDeleted

        self.horizonDetectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .horizonDetectionEnabled) ?? self.horizonDetectionEnabled
        self.useReferenceHorizonSmoothing = try c.decodeIfPresent(Bool.self, forKey: .useReferenceHorizonSmoothing) ?? self.useReferenceHorizonSmoothing
        self.referenceHorizonSmoothingMaxDistance = try c.decodeIfPresent(Int.self, forKey: .referenceHorizonSmoothingMaxDistance) ?? self.referenceHorizonSmoothingMaxDistance
        self.useReferenceHorizonBrightnessRefinement = try c.decodeIfPresent(Bool.self, forKey: .useReferenceHorizonBrightnessRefinement) ?? self.useReferenceHorizonBrightnessRefinement
        self.referenceHorizonBrightnessRefinementSearchRadius = try c.decodeIfPresent(Int.self, forKey: .referenceHorizonBrightnessRefinementSearchRadius) ?? self.referenceHorizonBrightnessRefinementSearchRadius
        self.referenceHorizonBrightnessRefinementHistogramBuckets = try c.decodeIfPresent(Int.self, forKey: .referenceHorizonBrightnessRefinementHistogramBuckets) ?? self.referenceHorizonBrightnessRefinementHistogramBuckets
        self.horizonSpikeRemovalEnabled = try c.decodeIfPresent(Bool.self, forKey: .horizonSpikeRemovalEnabled) ?? self.horizonSpikeRemovalEnabled
        self.horizonSpikeMaxWidth = try c.decodeIfPresent(Int.self, forKey: .horizonSpikeMaxWidth) ?? self.horizonSpikeMaxWidth
        self.horizonSpikeMaxDeviationFraction = try c.decodeIfPresent(Double.self, forKey: .horizonSpikeMaxDeviationFraction) ?? self.horizonSpikeMaxDeviationFraction
        self.horizonSpikeWindowHalf = try c.decodeIfPresent(Int.self, forKey: .horizonSpikeWindowHalf) ?? self.horizonSpikeWindowHalf
        self.useCombinedHorizonDetection = try c.decodeIfPresent(Bool.self, forKey: .useCombinedHorizonDetection) ?? self.useCombinedHorizonDetection
        self.useTemporalStaticHorizon = try c.decodeIfPresent(Bool.self, forKey: .useTemporalStaticHorizon) ?? self.useTemporalStaticHorizon
        self.temporalHorizonSampleCount = try c.decodeIfPresent(Int.self, forKey: .temporalHorizonSampleCount) ?? self.temporalHorizonSampleCount
        self.useHorizonConsensus = try c.decodeIfPresent(Bool.self, forKey: .useHorizonConsensus) ?? self.useHorizonConsensus
        self.useCannyForHorizonDetection = try c.decodeIfPresent(Bool.self, forKey: .useCannyForHorizonDetection) ?? self.useCannyForHorizonDetection
        self.cannyMinThreshold = try c.decodeIfPresent(Double.self, forKey: .cannyMinThreshold) ?? self.cannyMinThreshold
        self.cannyMaxThreshold = try c.decodeIfPresent(Double.self, forKey: .cannyMaxThreshold) ?? self.cannyMaxThreshold
        self.cannyUseL2Gradient = try c.decodeIfPresent(Bool.self, forKey: .cannyUseL2Gradient) ?? self.cannyUseL2Gradient

        self.numberOfFramesToProcessConcurrently = try c.decodeIfPresent(Int.self, forKey: .numberOfFramesToProcessConcurrently) ?? self.numberOfFramesToProcessConcurrently
        // Old configs have no profile and start at Full; their frame count waits in Custom.
        self.resourceProfile = try c.decodeIfPresent(ResourceProfile.self, forKey: .resourceProfile) ?? self.resourceProfile
        self.customResources = try c.decodeIfPresent(CustomResourceLimits.self, forKey: .customResources) ?? self.customResources
        self.resourceAutoTune = try c.decodeIfPresent(Bool.self, forKey: .resourceAutoTune) ?? self.resourceAutoTune


        self.allowEarthAlignment = try c.decodeIfPresent(Bool.self, forKey: .allowEarthAlignment) ?? self.allowEarthAlignment

        // Was previously not decoded, so a painted static reference horizon was lost on config
        // reload/resume even though it is encoded. Decode it for round-trip fidelity.
        self.hasStaticReferenceHorizon = try c.decodeIfPresent(Bool.self, forKey: .hasStaticReferenceHorizon) ?? self.hasStaticReferenceHorizon

        self.startupHorizonFrameIndices = try c.decodeIfPresent([Int].self, forKey: .startupHorizonFrameIndices) ?? self.startupHorizonFrameIndices
        self.startupHorizonFramePosition = try c.decodeIfPresent(Int.self, forKey: .startupHorizonFramePosition) ?? self.startupHorizonFramePosition

        self.alignmentMaxKeypoints = try c.decodeIfPresent(Int.self, forKey: .alignmentMaxKeypoints) ?? self.alignmentMaxKeypoints
        self.alignmentWriteDebugImages = try c.decodeIfPresent(Bool.self, forKey: .alignmentWriteDebugImages) ?? self.alignmentWriteDebugImages
        self.alignmentGroundHorizonExtension = try c.decodeIfPresent(Int.self, forKey: .alignmentGroundHorizonExtension) ?? self.alignmentGroundHorizonExtension
        self.alignmentSkyHorizonExtension = try c.decodeIfPresent(Int.self, forKey: .alignmentSkyHorizonExtension) ?? self.alignmentSkyHorizonExtension
        self.alignmentBaseImageDilateSize = try c.decodeIfPresent(Int.self, forKey: .alignmentBaseImageDilateSize) ?? self.alignmentBaseImageDilateSize
        self.alignmentBaseImageThresholdValue = try c.decodeIfPresent(Int.self, forKey: .alignmentBaseImageThresholdValue) ?? self.alignmentBaseImageThresholdValue
        // The divisor, or the bool it replaced. `try?` on both reads rather than `try`:
        // an old config.json holds `alignmentHalfResolutionKeypoints: true`, and
        // decodeIfPresent(Double.self) against a JSON bool THROWS typeMismatch rather
        // than returning nil — so a plain `try` here would fail the whole decode and
        // every resume of an existing sequence would die on it.
        // `try?` flattens the double optional, so nil here covers both "key absent" and
        // "key present but not a number" — and both should fall through to the legacy
        // read, so there is nothing to distinguish.
        if let divisor = try? c.decodeIfPresent(Double.self,
                                                forKey: .alignmentKeypointDetectionDivisor) {
            self.alignmentKeypointDetectionDivisor = divisor
            self.keypointDivisorWasChosen = true
        } else if let legacy = try? decoder.container(keyedBy: LegacyCodingKeys.self)
                    .decodeIfPresent(Bool.self, forKey: .alignmentHalfResolutionKeypoints) {
            // CodingKeys is synthesized from the stored property names, so renaming the
            // property renamed the on-disk key and the old one is no longer a case. A
            // second container keyed by its own enum is how the old name stays readable.
            self.alignmentKeypointDetectionDivisor = legacy ? 2.0 : 1.0
            self.keypointDivisorWasChosen = true
        }
        // Written by any star new enough to have the flag, and it wins over the inference
        // above: a config saved before `set(imageInfo:)` ever ran carries a divisor of 1.0
        // that nobody chose, and re-deriving it is right rather than honouring it.
        self.keypointDivisorWasChosen =
          try c.decodeIfPresent(Bool.self, forKey: .keypointDivisorWasChosen)
          ?? self.keypointDivisorWasChosen
        self.mergeStreamingThresholdMB = try c.decodeIfPresent(Int.self, forKey: .mergeStreamingThresholdMB) ?? self.mergeStreamingThresholdMB
        self.mergeLoadConcurrency = try c.decodeIfPresent(Int.self, forKey: .mergeLoadConcurrency) ?? self.mergeLoadConcurrency
        self.linearConnectorSeedConcurrency = try c.decodeIfPresent(Int.self, forKey: .linearConnectorSeedConcurrency) ?? self.linearConnectorSeedConcurrency
        self.linearConnectorNeighborHops = try c.decodeIfPresent(Int.self, forKey: .linearConnectorNeighborHops) ?? self.linearConnectorNeighborHops
        self.maxConcurrentKeypointOps = try c.decodeIfPresent(Int.self, forKey: .maxConcurrentKeypointOps) ?? self.maxConcurrentKeypointOps
        self.keypointCacheMaxMB = try c.decodeIfPresent(Int.self, forKey: .keypointCacheMaxMB) ?? self.keypointCacheMaxMB
        self.horizonMemoryMultiplier = try c.decodeIfPresent(Int.self, forKey: .horizonMemoryMultiplier) ?? self.horizonMemoryMultiplier
        self.horizonReservationFloorMB = try c.decodeIfPresent(Int.self, forKey: .horizonReservationFloorMB) ?? self.horizonReservationFloorMB
        

        self.starVersion = try c.decodeIfPresent(String.self, forKey: .starVersion) ?? self.starVersion

        self.numberFinalProcessingNeighborsNeeded = try c.decodeIfPresent(Int.self, forKey: .numberFinalProcessingNeighborsNeeded) ?? self.numberFinalProcessingNeighborsNeeded
        self.numberAlignedNeighborFrames = try c.decodeIfPresent(Int.self, forKey: .numberAlignedNeighborFrames) ?? self.numberAlignedNeighborFrames
        self.numberStaticNeighborFrames = try c.decodeIfPresent(Int.self, forKey: .numberStaticNeighborFrames) ?? self.numberStaticNeighborFrames        
        self.homographySmoothingEpsilon = try c.decodeIfPresent(Double.self, forKey: .homographySmoothingEpsilon) ?? self.homographySmoothingEpsilon
        self.supportedImageFileTypes = try c.decodeIfPresent([String].self, forKey: .supportedImageFileTypes) ?? self.supportedImageFileTypes

        self.horizonSearchSize = try c.decodeIfPresent([Int].self, forKey: .horizonSearchSize) ?? self.horizonSearchSize
        self.horizonSearchCropBounds = try c.decodeIfPresent([Double].self, forKey: .horizonSearchCropBounds) ?? self.horizonSearchCropBounds
        self.horizonSearchCropCount1 = try c.decodeIfPresent(Int.self, forKey: .horizonSearchCropCount1) ?? self.horizonSearchCropCount1
        self.horizonSearchCropCount2 = try c.decodeIfPresent(Int.self, forKey: .horizonSearchCropCount2) ?? self.horizonSearchCropCount2
        self.horizonSearchNarrowingRange = try c.decodeIfPresent(Double.self, forKey: .horizonSearchNarrowingRange) ?? self.horizonSearchNarrowingRange
        self.dpHorizonSmoothnessLambdaRange = try c.decodeIfPresent([Double].self, forKey: .dpHorizonSmoothnessLambdaRange) ?? self.dpHorizonSmoothnessLambdaRange
        self.dpHorizonSmoothnessLambdaCount = try c.decodeIfPresent(Int.self, forKey: .dpHorizonSmoothnessLambdaCount) ?? self.dpHorizonSmoothnessLambdaCount
        self.dpHorizonSobelWeightRange = try c.decodeIfPresent([Double].self, forKey: .dpHorizonSobelWeightRange) ?? self.dpHorizonSobelWeightRange
        self.dpHorizonSobelWeightCount = try c.decodeIfPresent(Int.self, forKey: .dpHorizonSobelWeightCount) ?? self.dpHorizonSobelWeightCount
        self.dpHorizonCannyWeightRange = try c.decodeIfPresent([Double].self, forKey: .dpHorizonCannyWeightRange) ?? self.dpHorizonCannyWeightRange
        self.dpHorizonCannyWeightCount = try c.decodeIfPresent(Int.self, forKey: .dpHorizonCannyWeightCount) ?? self.dpHorizonCannyWeightCount

        self.maxMatMemoryFraction = try c.decodeIfPresent(Double.self, forKey: .maxMatMemoryFraction) ?? self.maxMatMemoryFraction
        self.keypointMemoryMultiplier = try c.decodeIfPresent(Int.self, forKey: .keypointMemoryMultiplier) ?? self.keypointMemoryMultiplier
        self.outlierMemoryMultiplier = try c.decodeIfPresent(Int.self, forKey: .outlierMemoryMultiplier) ?? self.outlierMemoryMultiplier
        self.mergeMemoryMultiplier = try c.decodeIfPresent(Int.self, forKey: .mergeMemoryMultiplier) ?? self.mergeMemoryMultiplier

        // Where the finals go. Undecoded until now, which was the worst of the omissions:
        // encoding writes it, so `star <seq> <outputDir>` recorded it and the resume then
        // decoded nil and fell through to `outputSequenceDirname`'s `<outputPath>/<basename>`
        // branch. The resume therefore wrote its finals into a second, freshly created dir,
        // did not find the existing ones where `.final` is looked for (so every merge re-ran),
        // and `configManager.update` persisted the loss back into config.json.
        self.finalOutputDir = try c.decodeIfPresent(String.self, forKey: .finalOutputDir) ?? self.finalOutputDir

        self.progressBarLength = try c.decodeIfPresent(Int.self, forKey: .progressBarLength) ?? self.progressBarLength
        self.previewWidth = try c.decodeIfPresent(Int.self, forKey: .previewWidth) ?? self.previewWidth
        self.previewHeight = try c.decodeIfPresent(Int.self, forKey: .previewHeight) ?? self.previewHeight
        self.thumbnailWidth = try c.decodeIfPresent(Int.self, forKey: .thumbnailWidth) ?? self.thumbnailWidth
        self.thumbnailHeight = try c.decodeIfPresent(Int.self, forKey: .thumbnailHeight) ?? self.thumbnailHeight
        self.outlierGroupPaintBorderPixels = try c.decodeIfPresent(Double.self, forKey: .outlierGroupPaintBorderPixels) ?? self.outlierGroupPaintBorderPixels
        self.outlierGroupPaintBorderInnerWallPixels = try c.decodeIfPresent(Double.self, forKey: .outlierGroupPaintBorderInnerWallPixels) ?? self.outlierGroupPaintBorderInnerWallPixels
        self.referenceHorizonNeighborhoodSize = try c.decodeIfPresent(Int.self, forKey: .referenceHorizonNeighborhoodSize) ?? self.referenceHorizonNeighborhoodSize

        // `Processor.init` overwrites these from the sequence's first frame via
        // `set(imageInfo:)`, so leaving them undecoded was benign for the cli. Decoded
        // anyway: nothing guarantees every consumer of a config.json runs that path, and
        // "encoded but not decoded" is the property this whole initializer has to hold.
        self.imageWidth = try c.decodeIfPresent(Int.self, forKey: .imageWidth) ?? self.imageWidth
        self.imageHeight = try c.decodeIfPresent(Int.self, forKey: .imageHeight) ?? self.imageHeight
        self.imageBytesPerPixel = try c.decodeIfPresent(Int.self, forKey: .imageBytesPerPixel) ?? self.imageBytesPerPixel
        self.imageBitsPerComponent = try c.decodeIfPresent(Int.self, forKey: .imageBitsPerComponent) ?? self.imageBitsPerComponent
        self.fileExtension = try c.decodeIfPresent(String.self, forKey: .fileExtension) ?? self.fileExtension
        self = Config.validatedAndLogged(self)
    }

    /// Expand a [min, max] range and a step count into an array of evenly-spaced values.
    /// - count=1 → [min]  (single value; if min==max this is just that value)
    /// - count=2 → [min, max]
    /// - count>2 → min, min+step, …, max
    public static func expandRange(_ range: [Double], count: Int) -> [Double] {
        guard range.count >= 2 else { return [range.first ?? 0] }
        let lo = range[0]
        let hi = range[1]
        let n  = max(1, count)
        if n == 1 { return [lo] }
        let step = (hi - lo) / Double(n - 1)
        return (0..<n).map { lo + Double($0) * step }
    }

    /// Convenience accessors that expand the range+count pairs into value arrays.
    public var dpHorizonSmoothnessLambdaValues: [Double] {
        Config.expandRange(dpHorizonSmoothnessLambdaRange, count: dpHorizonSmoothnessLambdaCount)
    }
    public var dpHorizonSobelWeightValues: [Double] {
        Config.expandRange(dpHorizonSobelWeightRange, count: dpHorizonSobelWeightCount)
    }
    public var dpHorizonCannyWeightValues: [Double] {
        Config.expandRange(dpHorizonCannyWeightRange, count: dpHorizonCannyWeightCount)
    }

    // 0.0.2 added more detail group hough transormation analysis, based upon a data set
    // 0.0.3 included the data set analysis to include group size and fill, and to use histograms
    // 0.0.4 included .inStreak final processing
    // 0.0.5 added pixel overlap between outlier groups
    // 0.0.6 fixed streak processing and added another layer afterwards
    // 0.0.7 really fixed streak processing and lots of refactoring
    // 0.0.8 got rid of more false positives with weighted scoring and final streak tweaks
    // 0.0.9 softer outlier boundries, more streak tweaks, outlier overlap adjustments
    // 0.0.10 add alpha on soft outlier boundries, speed up final process some, fix memory problem
    // 0.0.11 fix soft outlier boundries, better constants, initial group filter
    // 0.0.12 fix a streak bug, other small fixes
    // 0.1.0 added height based size constraints, runs faster, gets 95% or more airplanes
    // 0.1.1 updatable logging, try to improve speed
    // 0.1.2 lots of speed/memory usage improvements, better updatable log
    // 0.1.3 started to add the gui
    // 0.2.0 added first gui, outlier groups can be saved, and reloaded with config
    // 0.3.0 added machine learning group classification, better threading, and more
    // 0.3.1 added release scripts for distribution, plus bug fixes
    // 0.3.2 fixed bugs, speed up tree forest, removes small outlier group dismissal
    // 0.3.3 speed up outlier saving, bug fixes, code improvements, renamed to star
    // 0.3.4 lots of UI improvements
    // 0.4.0 star alignment
    // 0.4.1 fixes after star alignment, better constants
    // 0.4.2 clean up memory usage during outlier detection, save outlier pixels as 16 bit, not 32
    // 0.4.3 subtraction images saved and re-used when available
    // 0.4.4 border painting enabled with config options
    // 0.5.0 blobber
    // 0.5.1 write validation images and use them for new outliers if present
    // 0.6.0 kernel hough transform and new blob to outlier group logic
    // 0.6.1 rewrote outlier detection logic to find smaller groups better
    // 0.6.2 added IsolatedBolbRemover, and BlobSmasher, tweaked lots of other blob stuff as well
    // 0.6.3 more cleanup, removed outlierMaxThreshold, changed how this is represented (/4 gone)
    // 0.6.4 attempted speed up, more blob filtering
    // 0.6.5 re-worked blob detection again, added separate DetectionType
    // 0.6.6 re-wrote outlier saving, using one image per frame for outlier data now
    // 0.6.7 y-axis outlier images, two new classfication features
    // 0.7.0 swift 6, blob updates, gui a lot better, KHT works, display lines, etc
    // 0.7.1 completely reworked excessive processing mode, memory fixes, blob processing window,
    //       custom blob processing, more user prefs
    //       dustbin filled by adding another .isolated decision tree before inter-frame processing
    // 0.7.3 small blobs as image / lots of other gui updates / fixes
    //       32bit BlobID
    //       fix HoughLineMatrix processor
    //       add shovel to gui
    //       cursors and icons in gui
    //       lots of renaming
    //       debug logging view
    //       lines better connected, fixed LinearBlobConnector
    //       use multiple aligned images to clean up really noisy frame sequences
    // 0.8.0 embed ffmpeg, ffprobe and align_image_stack in the app properly
    //       allow starting directly with a video and having the image sequence extracted
    //       ability to render to video from gui
    // 0.8.1 fix bug with non-standard incoming filenames
    // 0.9.0 add horizon detection
    //       add ground alignment images
    //       adjust pixel removal to use ground image when appropriate
    //       replace align_image_stack with custom opencv2 SIFT code for speed and accuracy
    //       move image subtraction logic to opencv2 for speed
    //       add MatWrapper for better cv::Mat memory handling
    //       fix shovel bug
    //       better hovering logic
    // 0.9.1 every PixelatedImage is a cv::Mat
    //       better image caching, uses less ram
    //       upgrade sheet on startup if there is a new version
    //       fix bug where outliers got way to large
    //       add memory stats on left panel
    //       add re-processing mode to right panel for easier re-processing
    // 0.10.0 added automatic as new processing mode
    //        much improved initial instructions view
    //        bug fixes
    //        lots of horizon calculation improvements
    // 0.10.1 save full image alignment info
    //        add alignment params to config and UI
    //        add support for jpeg and other file types
    // 0.10.2 a lot of small 8 bit image fixes
    // 0.10.3 added alignment info window
    //        added fix bad alignment button (use existing homography)
    //        added second pass of alignment to fix bad alignment automatically
    // 0.10.4 fixed second pass of alignment to actually work
    //        updated deviation checks to use a min/max range, not median
    // 0.10.5 added more status and error reporting
    //        single thread alignment pre frame for better results
    // 0.10.6 added graph processing, split up processing into smaller chunks
    //        added alignment validation to estimate alignment for frames without enough stars
    //        bug fixes, runs a lot faster, less ram (hopefully)
    //        resurrected CLI
    // 0.10.7 adaptive horizon detection
    //        resurrected merged horizons
    //        finds best static horizon
    //        much faster preview generation in GUI
    //        much faster startup in GUI
    // 0.11.0 new horizon work
    //        grid mode
    //        linux cli support
    //        lots more
    // 0.11.1 use github actions for release
    //        windows cli support
    // 0.11.2 lots of memory and speed improvements
    //        more unit tests and bug fixes
    // 0.11.3 better crash and error reporting across the board
    // 0.11.4 add internationalization to 22 languages
    //        stop the merge emitting black borders on the first and last frames
    //        speed up re-running a sequence
    //        stop the low-memory alert crying wolf and taking the window with i    // 0.11.5 add horizon adjustment via homography
    //        add processing modal
    // 0.12.0 gpu support
    //        uses less ram
    //        kotlin client
    //        earth alignment works
    //        compile ffmpeg for all platforms
    // 0.12.1 windows kotlin fixes
    // 0.12.2 windows kotlin fixes
    // 0.12.3 windows kotlin fixes
    // 0.12.4 better ffmpeg support (missing arm arch on macos)
    // 0.12.5 better alignment
    //        cloud merge option
    // 0.12.6 video decode in background
    //        UI improvements
    // 0.12.7 new graphics, better UI
    // 1.0.0  horizon test submission logic
    //        lots of other small fixes


    public var starVersion = Config.latestVersion

    public static let latestVersion = "1.0.1"

    // defaults to basename below if not set
    public var finalOutputDir: String? = nil
    
    public var basename: String {
        let _basename = "\(self.imageSequenceDirname)-star-v-\(self.starVersion)"
          .sanitized
        return _basename.replacingOccurrences(of: ".", with: "_")
    }

    public var outlierOutputDirname: String {
        "\(self.tempOutputPath)/outliers"
    }
    
    /// Where `writeJson(named:)` puts `filename`.
    ///
    /// A filename carrying a directory component already says where it goes.  That is how
    /// the cli hands a saved config path back in on resume, and how stard names its
    /// session dir.  A bare filename lives under tempOutputPath, which is how a fresh
    /// image sequence run passes plain "config.json".
    ///
    /// This used to ask whether filename had tempOutputPath as a prefix, which only
    /// recognised the absolute-and-identical case: a relative resume path like
    /// 'star_temp_foo/config.json' got appended to the absolute tempOutputPath read out
    /// of that same file, doubling the dirname.
    ///
    /// The cli's post-run cleanup resolves the same path to decide what to spare, so this
    /// stays the one answer to where the config file lands.
    public func jsonPath(named filename: String) -> String {
        var dirname = filename.pathDeletingLastComponent
        if dirname.isEmpty { dirname = self.tempOutputPath }
        return "\(dirname)/\(filename.pathLastComponent)"
    }

    /// Writes the config as JSON, replacing any existing file atomically (a temporary file
    /// renamed over the destination), so a failure leaves the previous file whole.
    /// Throws when encoding or writing fails.  An existing file with `overwrite` false is
    /// a quiet no-op.
    public func writeJson(named filename: String, overwrite: Bool = false) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]

        let jsonData = try encoder.encode(self)

        let fullPath = self.jsonPath(named: filename)
        let dirname = fullPath.pathDeletingLastComponent

        if FileManager.default.fileExists(atPath: fullPath),
           !overwrite
        {
            Log.w("cannot write to \(fullPath), it already exists")
            return
        }

        // the dir may not exist yet on a fresh image sequence run.
        mkdir(dirname)

        let url = URL(fileURLWithPath: fullPath)
        try Config.retryingSharingViolation {
            try jsonData.write(to: url, options: .atomic)
        }
        Log.d("wrote \(fullPath)")
    }

    /// True for a Windows sharing violation (Win32 32) or access denied (5), possibly nested
    /// as an underlying error of a Cocoa error.
    static func isTransientSharingError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain.contains("Win32"), ns.code == 32 || ns.code == 5 { return true }
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? Error,
           isTransientSharingError(under) { return true }
        let text = String(describing: error)
        return text.contains("Win32Error(code: 32)") || text.contains("Win32Error(code: 5)")
    }

    /// Runs `body`, retrying a transient sharing violation with a doubling delay for a bounded
    /// total (`budget` seconds). Any other error, and the last one once the budget is spent,
    /// is thrown unchanged.
    static func retryingSharingViolation(budget: Double = 2.0,
                                         firstDelay: Double = 0.025,
                                         sleeper: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) },
                                         _ body: () throws -> Void) throws
    {
        var delay = firstDelay
        var spent = 0.0
        while true {
            do {
                try body()
                return
            } catch {
                guard isTransientSharingError(error), spent + delay <= budget else { throw error }
                Log.w("write hit a sharing violation, retrying in \(delay)s: \(error)")
                sleeper(delay)
                spent += delay
                delay *= 2
            }
        }
    }

    /// Bytes in one uncompressed source frame.
    ///
    /// Truthful about the source, which is what `mergeStreams` and
    /// `residentBuildExtraMultiplier` need: they reason about frames actually held in
    /// memory. For sizing a *reservation*, use `workingFrameBytes` instead.
    ///
    /// Zero until `set(imageInfo:)` has been called, which is the condition
    /// `FrameGraphBuilder.build` warns loudly about: a zero here silently disables
    /// all memory gating.
    public var rawImageBytes: UInt64 {
        UInt64(imageWidth) * UInt64(imageHeight) * UInt64(max(imageBytesPerPixel, 1))
    }

    /// Components per pixel of the source, e.g. 3 for BGR at any depth.
    ///
    /// 0 when it cannot be derived, which needs `imageBitsPerComponent` as well as
    /// `imageBytesPerPixel`. `set(imageInfo:)` always sets both together.
    public var componentsPerPixel: Int {
        let bytesPerComponent = imageBitsPerComponent / 8
        guard bytesPerComponent > 0 else { return 0 }
        return max(max(imageBytesPerPixel, 1) / bytesPerComponent, 1)
    }

    /// Bytes of one frame at the depth the pipeline actually works in — the unit every
    /// memory multiplier in this file was derived against.
    ///
    /// All of those multipliers were measured on 16-bit 3-channel input, and the costs
    /// they describe barely depend on the source depth:
    ///
    ///   - SIFT's scale space is CV_32F over the gray it is handed, so the 42x figure is
    ///     per pixel — an 8-bit source builds exactly the same pyramid.
    ///   - the blobber's `[[SortablePixel?]]` is 24 bytes per pixel regardless of depth.
    ///   - `finishSelective` promotes to 16 bits via `ensure16Bits` and works there.
    ///
    /// So an 8-bit source does not make that work cheaper — but it does halve
    /// `rawImageBytes`, which would halve every reservation while the work stayed the
    /// same. Flooring the per-pixel figure at the 16-bit working depth keeps the
    /// multipliers meaning what they were measured to mean, on any source depth.
    ///
    /// A source deeper than 16 bits is not shrunk: 32-bit input reserves against its own
    /// size, since the pipeline will be carrying that.
    /// Falls back to `rawImageBytes` when the component depth is unknown. Without it,
    /// 3 bytes per pixel could be 8-bit BGR (working depth 6) or a 24-bit single
    /// component (working depth 3), and guessing the first would double every
    /// reservation for any config that happens not to carry the field.
    public var workingFrameBytes: UInt64 {
        let perPixel = workingBytesPerPixel
        guard perPixel > 0 else { return rawImageBytes }
        return UInt64(imageWidth) * UInt64(imageHeight) * UInt64(perPixel)
    }

    /// The per-pixel half of `workingFrameBytes` — see there for why the source depth is
    /// floored at the 16-bit working depth.
    ///
    /// Separate from `workingFrameBytes` because the resolution advice in
    /// `keypointDivisorAdvice` needs the per-pixel cost without a resolution baked into
    /// it: it divides a memory budget by it to get back a pixel count.
    ///
    /// 0 when the component depth is unknown, the same condition under which
    /// `workingFrameBytes` falls back to `rawImageBytes`.
    public var workingBytesPerPixel: Int {
        let components = componentsPerPixel
        guard components > 0 else { return 0 }
        return max(max(imageBytesPerPixel, 1), 2 * components)
    }

    /// Whether a merge of `sourceCount` frames streams its sources to scratch at this
    /// frame size, rather than holding all of them at once.
    ///
    /// Mirrors the threshold check in `ia_align_and_median_merge` and
    /// `ia_median_merge_image_with_filenames`. The estimate and the code have to agree
    /// on this, or a reservation ends up describing the path that was not taken.
    ///
    /// For an 8-bit source this reads low, because `rawImageBytes` counts source bytes
    /// per pixel while the C++ check measures the 16-bit working frame. That errs
    /// toward calling a merge resident, i.e. toward the larger reservation.
    public func mergeStreams(sourceCount: Int) -> Bool {
        guard mergeStreamingThresholdMB > 0 else { return false }
        let sources = UInt64(max(sourceCount, 0))
        return rawImageBytes * sources > UInt64(mergeStreamingThresholdMB) * 1024 * 1024
    }

    /// Extra multiples of the raw frame for whichever merge inside a merge or outlier
    /// op holds all of its sources at once, or 0 when they all stream.
    ///
    /// Two merges can run inside those ops, and each is streamed or resident on its
    /// own source count, so the thresholds are crossed at different frame sizes:
    ///   - the star-aligned build, `numberAlignedNeighborFrames` + 1 sources;
    ///   - the static-earth build, `numberStaticNeighborFrames` + 1 sources, which
    ///     with the default 16 stays resident up to a much smaller frame than the
    ///     aligned build does.
    /// They happen one after the other, so the larger of the two is what has to be
    /// covered rather than their sum.
    ///
    /// A resident build holds every source instead of one, and the sources are what
    /// grows with the neighbour count: measured at 42MP, 8 aligned neighbours cost
    /// 9.03x resident against 3.02x streaming, i.e. 6 more multiples of the frame for
    /// 8 neighbours. Charged as `neighbours - 1` so the same shape covers the
    /// 16-neighbour static build with a little margin rather than exactly.
    ///
    /// This is what the old flat 14 was missing: the static-earth build is resident by
    /// default and needs ~18x, which is why merge ops in a 12MP run were logging OVER
    /// RESERVATION against it.
    ///
    /// Since `mergeStreamingThresholdMB` rose to 8192 that is no longer the small-frame
    /// case — it is every frame size up to 84MP, so this term now carries the estimate
    /// for a normal run rather than an edge of one. Worth checking the arithmetic
    /// against what the C++ actually holds: `ia_median_merge_image_with_filenames`
    /// peaks at `count + 2` whole frames resident (the base, every decoded source, and
    /// the output medianImageFromMats allocates while they are all still live), so 18
    /// at the default 16 static neighbours. Charged here as 15, plus
    /// `mergeMemoryMultiplier`'s 6 for the op's own frames, is 21. Covered.
    /// Pass the ACTUAL neighbour counts for the frame, not the configured ones.
    /// `FrameAlignmentProcessor.calculateNeighborIndices` clamps to the sequence bounds,
    /// so a frame near either end — or any frame at all in a sequence shorter than the
    /// configured count — has fewer neighbours than configured. Charging for eight when
    /// one exists over-reserves by seven whole frames: measured on a 2-frame 24MP
    /// sequence, an outlier op reserved 2197MB (16x) and used 255MB, and a merge op
    /// 1785MB (13x) against 137MB.
    ///
    /// `nil` means the caller could not determine the count, and falls back to the
    /// configured value — over-reserving, which only costs concurrency, rather than
    /// under-reserving, which costs the machine. An actual 0 is honoured as 0: a frame
    /// really can have no neighbours (the only frame of a single-frame sequence does),
    /// and a merge with no sources to merge holds nothing extra.
    public func residentBuildExtraMultiplier(alignedNeighbours: Int?,
                                             staticNeighbours: Int?) -> Int {
        let aligned = alignedNeighbours ?? numberAlignedNeighborFrames
        // The static-earth build only runs when the earth is median-merged in place, i.e.
        // the tripod head did not move (the `alignmentType == .earth,
        // !config.tripodHeadWasMoving` branch in FrameAlignmentProcessor). On a moving
        // run the earth is aligned with `aligned` neighbours instead, so charging for the
        // 17-source resident build there reserved 21x where 13x is held — on the
        // reference sequence that capped 12 admissible merge ops at 7.
        let statics = tripodHeadWasMoving ? 0 : (staticNeighbours ?? numberStaticNeighborFrames)

        var extra = 0
        if !mergeStreams(sourceCount: aligned + 1) {
            extra = max(extra, aligned - 1)
            // The cloud-aware stage runs after the star warps are released and holds its
            // own set: one cloud-aligned layer per neighbour, the merge of them, and the
            // base and star merge it refines — one frame more than the star build's
            // warps, the base and its output.  The float planes it works in (the error,
            // the weight, a few filter scratches) are a few frames' worth of 4 bytes a
            // pixel against 6 for the frame, and are not held alongside the layers.
            //
            // Measured, and the reason this is one frame and not more: 12 frames of the
            // 12MP fx3-1 sequence through the cli at `--num-concurrent-renders 1` with
            // `--log-op-memory`, flag off and flag on.  Every merge op's peak is the same
            // to within 11MB (+892MB against +892MB, +961 against +958, +686 against
            // +692), so at that size the stage fits inside what the star build already
            // reserves, which was 77-87% used.  The extra frame is the analytic margin,
            // not a measured need.
            if cloudAwareMerge { extra = max(extra, aligned) }
        }
        if !mergeStreams(sourceCount: statics + 1) {
            extra = max(extra, statics - 1)
        }
        return max(extra, 0)
    }

    /// Extra multiples of the raw frame for the sources a merge has in flight beyond the
    /// first, from `mergeLoadConcurrency`.
    ///
    /// A worker on the aligned path holds two frames at its peak — the decoded
    /// neighbour and the warp destination it is filling — and releases the neighbour on
    /// the way out, so `2 * (concurrency - 1)` is what the extra workers can hold at
    /// once beyond what the serial loop held. That is the worst case rather than the
    /// measured one: at 42MP with 8 neighbours, going from 1 worker to 4 moved peak RSS
    /// from 2.13GB to 2.83GB, which is 2.9 frames against the 6 charged here, because
    /// four workers do not reach their own peaks together. Over-reserving costs
    /// concurrency; under-reserving costs the machine, and this is the term that would
    /// have to be wrong for a whole frame at a time.
    ///
    /// Charged whether or not the build is resident. The streaming path does not use
    /// concurrency at all, so for it this over-reserves — but a streaming merge is
    /// already the cheap case, and only above 84MP at the default threshold.
    public var concurrentLoadExtraMultiplier: Int {
        2 * max(mergeLoadConcurrency - 1, 0)
    }

    /// What one merge op should reserve, as a multiple of the raw frame.
    /// See `residentBuildExtraMultiplier` for what the counts mean, and what `nil` costs.
    public func effectiveMergeMemoryMultiplier(alignedNeighbours: Int?,
                                              staticNeighbours: Int?) -> Int {
        mergeMemoryMultiplier
          + residentBuildExtraMultiplier(alignedNeighbours: alignedNeighbours,
                                         staticNeighbours: staticNeighbours)
          + concurrentLoadExtraMultiplier
    }

    /// What one outlier op should reserve, as a multiple of the raw frame.
    /// See `residentBuildExtraMultiplier` for what the counts mean, and what `nil` costs.
    public func effectiveOutlierMemoryMultiplier(alignedNeighbours: Int?,
                                                staticNeighbours: Int?) -> Int {
        outlierMemoryMultiplier
          + residentBuildExtraMultiplier(alignedNeighbours: alignedNeighbours,
                                         staticNeighbours: staticNeighbours)
          + concurrentLoadExtraMultiplier
    }

    /// The result of `keypointConcurrency(physicalMemory:)`.
    public struct KeypointConcurrency: Sendable {
        /// How many keypoint ops may run at once — the smallest of the terms below.
        public let limit: Int
        /// How many `bytesPerOp` reservations fit in `budget`, or nil when image
        /// dimensions are unknown and the budget term cannot be computed at all.
        public let budgetLimit: Int?
        /// `workingFrameBytes × effectiveKeypointMemoryMultiplier()`.
        public let bytesPerOp: UInt64
        /// `physicalMemory × maxMatMemoryFraction`.
        public let budget: UInt64
        /// Which term actually decided `limit` — worth logging, because it tells you
        /// which knob will change anything.
        public let binding: String
    }

    /// How many keypoint ops may run concurrently, and which limit is binding.
    ///
    /// Three independent terms, smallest wins:
    ///   - the memory budget: `budget / (workingFrameBytes × effectiveKeypointMemoryMultiplier())`
    ///   - `numberOfFramesToProcessConcurrently`, the pipeline-wide concurrency
    ///   - `maxConcurrentKeypointOps`, an explicit keypoint-only cap when non-zero
    ///
    /// Keeping these separate is the point. Previously only the first existed, so the
    /// memory multiplier was the sole concurrency knob — and it was inert whenever the
    /// frame count was the smaller term, which is why it appeared to do nothing at
    /// 12MP and everything at 42MP.
    public func keypointConcurrency(physicalMemory: UInt64) -> KeypointConcurrency {
        let budget = UInt64(Double(physicalMemory) * effectiveMemoryFraction)
        // The memory term uses the CHEAPEST path's reservation, so this limiter never refuses
        // what the ledger would admit: the ledger (MemoryMonitor) is the real memory gate and
        // charges each op its own path's figure, sky or earth. With one gate for both kinds
        // of op, sizing it from the dearest path (as a single multiplier did) capped the
        // count at what the sky ops alone fit, though earth ops cost a quarter to a third less.
        let multiplier = min(effectiveKeypointMemoryMultiplier(for: .sky),
                             effectiveKeypointMemoryMultiplier(for: .earth))
        let bytesPerOp = workingFrameBytes * UInt64(max(multiplier, 1))

        var limit = frameConcurrency
        var binding = "frame concurrency"

        var budgetLimit: Int? = nil
        if bytesPerOp > 0 {
            let fits = Int(max(1, budget / bytesPerOp))
            budgetLimit = fits
            if fits < limit {
                limit = fits
                binding = "memory budget"
            }
        }

        // A cap, never an override: it can lower the limit but not raise it past what
        // the budget allows.
        if maxConcurrentKeypointOps > 0, maxConcurrentKeypointOps < limit {
            limit = maxConcurrentKeypointOps
            binding = "maxConcurrentKeypointOps"
        }

        return KeypointConcurrency(limit: limit,
                                   budgetLimit: budgetLimit,
                                   bytesPerOp: bytesPerOp,
                                   budget: budget,
                                   binding: binding)
    }

    /// The divisor to suggest when full resolution does not fit the machine.
    ///
    /// 1.5 rather than 2: it recovers 2.25x of the 4x that 2 does, and on 42MP frames the
    /// two outputs were compared side by side and 1.5 was indistinguishable from 1.0 while
    /// 2 was visibly softer. Shared with the GUI so the up-front prompt and any test
    /// asserting on it cannot drift apart.
    public static let recommendedReducedKeypointDivisor: Double = 1.5

    /// Whether this machine can keep its cores busy detecting keypoints on this
    /// sequence at full resolution, and what to suggest when it cannot.
    ///
    /// See `keypointDivisorAdvice(physicalMemory:)`.
    public struct KeypointDivisorAdvice: Sendable, Equatable {
        /// True when the memory budget, not the core count, is what limits full
        /// resolution keypoint concurrency for this sequence on this machine.
        public let reduceRecommended: Bool
        /// `Config.recommendedReducedKeypointDivisor` when `reduceRecommended`, else 1.0.
        public let recommendedDivisor: Double
        /// The largest frame, in pixels, this machine can detect on at full resolution
        /// without the budget throttling concurrency. `reduceRecommended` is exactly
        /// `imagePixels > thresholdPixels`.
        public let thresholdPixels: Int
        /// This sequence's frame, in pixels.
        public let imagePixels: Int
        /// How many keypoint ops actually run at once at full resolution...
        public let fullResolutionConcurrency: Int
        /// ...against how many the pipeline would run if memory were free.
        public let frameConcurrency: Int
    }

    /// Where the up-front keypoint divisor prompt should kick in, for this sequence on
    /// this machine.
    ///
    /// Not a new heuristic — it is `keypointConcurrency(physicalMemory:)` solved for the
    /// resolution at which its two terms cross. Below the crossover the core count is
    /// binding, so a divisor buys a little per-op speed and no concurrency; at or above
    /// it the memory budget is binding, so the divisor buys concurrency directly and is
    /// the difference between a machine that is busy and one that is waiting on RAM.
    /// That crossover is also the observable the user reports: on a 128GB 18-core
    /// (36 logical) iMac Pro, 12MP frames run full resolution comfortably and 42MP ones
    /// throttle to 10 of 36 concurrent ops, and the arithmetic below puts the boundary at
    /// 12.9MP with no fitting.
    ///
    ///     thresholdPixels = physicalMemory x maxMatMemoryFraction
    ///                       / (numberOfFramesToProcessConcurrently
    ///                          x workingBytesPerPixel x keypointMemoryMultiplier)
    ///
    /// Deliberately `keypointMemoryMultiplier` and not
    /// `effectiveKeypointMemoryMultiplier()`: the question is what full resolution would
    /// cost, so the answer must not move once a divisor is already set.
    ///
    /// It scales with every term for a reason. Physical memory and the working depth are
    /// the machine and the footage. `numberOfFramesToProcessConcurrently` is in there
    /// because a machine with more cores wants more ops in flight to fill them, so it runs
    /// out of memory at a *smaller* frame — a 16GB 8-core laptop crosses over around 7MP,
    /// a 192GB Ultra around 29MP.
    ///
    /// `nil` when `set(imageInfo:)` has not run: without dimensions and depth there is no
    /// resolution to compare and no per-pixel cost to compare it against. Callers should
    /// treat that as "say nothing", not as "recommend a divisor".
    public func keypointDivisorAdvice(physicalMemory: UInt64) -> KeypointDivisorAdvice? {
        let perPixel = workingBytesPerPixel
        let pixels = imageWidth * imageHeight
        guard perPixel > 0, pixels > 0, physicalMemory > 0 else { return nil }

        let frameConcurrency = self.frameConcurrency
        // What full resolution would cost on the sky path actually in use (it is the dearer
        // of the two), so the answer does not move once a divisor is already set.
        var fullResolution = self
        fullResolution.alignmentKeypointDetectionDivisor = 1.0
        let bytesPerPixelPerOp = perPixel * max(
          fullResolution.effectiveKeypointMemoryMultiplier(for: .sky), 1)
        let budget = Double(physicalMemory) * effectiveMemoryFraction

        // The largest frame that still fits frameConcurrency ops in the budget.
        let threshold = Int(budget / Double(frameConcurrency * bytesPerPixelPerOp))

        // How many fit at this frame size. floor(x) < n is exactly x < n for integer n,
        // so this is `> threshold` and the two can never disagree at the boundary.
        let fits = max(1, Int(budget / Double(pixels * bytesPerPixelPerOp)))
        let reduce = fits < frameConcurrency

        return KeypointDivisorAdvice(
          reduceRecommended: reduce,
          recommendedDivisor: reduce ? Self.recommendedReducedKeypointDivisor : 1.0,
          thresholdPixels: max(threshold, 1),
          imagePixels: pixels,
          fullResolutionConcurrency: min(fits, frameConcurrency),
          frameConcurrency: frameConcurrency)
    }

    public var dirForKeypointData: String {
        "\(self.tempOutputPath)/keypoints"
    }

    /// Filename of a frame's persisted OpenCV feature set, within `dirForKeypointData`.
    ///
    /// Keyed by detection scale, because a descriptor describes the image patch at the
    /// resolution it was detected at. A feature set found at one divisor must never be
    /// matched against one found at another, so each divisor gets its own file
    /// (`3.sky.yaml`, `3.sky.half.yaml`, `3.sky.div1.50.yaml`) and changing
    /// `alignmentKeypointDetectionDivisor` cannot pick up the wrong one.
    ///
    /// The two names the bool era wrote are kept exactly — no suffix at 1.0 and `.half`
    /// at 2.0 — so feature files already on disk stay valid instead of being orphaned.
    /// Nothing prunes `dirForKeypointData`, so an orphan is silent waste rather than an
    /// error, but there is no reason to create it.
    ///
    /// Everything else is `.div<divisor>` to two decimals, from
    /// `quantizedKeypointDivisor` rather than the raw value, so the name is stable across
    /// runs and float formatting can never produce `.div1.4999999999999998`.
    ///
    /// Build the name here rather than at each call site: the base frame and each of its
    /// neighbours are loaded from different places, and they must all agree.
    public func keypointFilename(frameIndex: Int, ofType type: FrameViewMode) -> String? {
        let divisor = self.quantizedKeypointDivisor
        let scaleSuffix: String
        if divisor <= 1.0 {
            scaleSuffix = ""
        } else if divisor == 2.0 {
            scaleSuffix = ".half"
        } else {
            scaleSuffix = String(format: ".div%.2f", divisor)
        }
        switch type {
        case .starAligned:  return "\(frameIndex).sky\(scaleSuffix).kpb"
        case .earthAligned: return "\(frameIndex).earth\(scaleSuffix).kpb"
        default:            return nil
        }
    }

    /// Full path to a frame's persisted OpenCV feature set — `dirForKeypointData`
    /// joined with `keypointFilename`.
    ///
    /// Every reader and writer of a feature file has to agree on this exact string, so
    /// the join lives here with the name rather than at each call site.
    public func keypointPath(frameIndex: Int, ofType type: FrameViewMode) -> String? {
        guard let filename = keypointFilename(frameIndex: frameIndex, ofType: type)
        else { return nil }
        return "\(dirForKeypointData)/\(filename)"
    }

    /// The extension new feature files get: a compact binary layout (`STARKP01`), which loads
    /// in milliseconds where the YAML `cv::FileStorage` wrote took ~170 ms a frame.
    public static let keypointExtension = "kpb"
    /// The extension earlier versions wrote.  Those files still load.
    public static let legacyKeypointExtension = "yaml"

    /// The `.yaml` twin of a `.kpb` keypoint path, the name earlier versions wrote.
    public static func legacyKeypointPath(forKeypointPath path: String) -> String {
        let suffix = "." + keypointExtension
        guard path.hasSuffix(suffix) else { return path }
        return String(path.dropLast(suffix.count)) + "." + legacyKeypointExtension
    }

    /// The `.yaml` path for a frame's feature set, as an older version named it.
    public func legacyKeypointPath(frameIndex: Int, ofType type: FrameViewMode) -> String? {
        keypointPath(frameIndex: frameIndex, ofType: type)
          .map { Config.legacyKeypointPath(forKeypointPath: $0) }
    }

    /// The feature file that is on disk for this frame: `.kpb` first, then a legacy `.yaml`.
    /// `nil` when neither exists.
    public func existingKeypointPath(frameIndex: Int, ofType type: FrameViewMode) -> String? {
        guard let path = keypointPath(frameIndex: frameIndex, ofType: type) else { return nil }
        return Config.existingKeypointPath(forKeypointPath: path)
    }

    public static func existingKeypointPath(forKeypointPath path: String) -> String? {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) { return path }
        let legacy = legacyKeypointPath(forKeypointPath: path)
        if legacy != path, fm.fileExists(atPath: legacy) { return legacy }
        return nil
    }


    public func dirForImage(ofType type: FrameViewMode,
                            atSize size: ImageDisplaySize = .original) -> String?
    {
        switch type {
        case .original:
            switch size {
            case .original:
                return "\(self.imageSequencePath)/\(self.imageSequenceDirname)"
            case .preview:
                return "\(self.tempOutputPath)/previews"
            case .thumbnail:
                return "\(self.tempOutputPath)/thumbnails"
            }
        case .starAligned:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/aligned"

            case .preview:
                return "\(self.tempOutputPath)/aligned-previews"
            case .thumbnail:
                return nil
            }
        case .failedStarAligned:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/failed-aligned"

            case .preview:
                return "\(self.tempOutputPath)/failed-aligned-previews"
            case .thumbnail:
                return nil
            }
        case .failedEarthAligned:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/earth-failed-aligned"

            case .preview:
                return "\(self.tempOutputPath)/earth-failed-aligned-previews"
            case .thumbnail:
                return nil
            }
        case .earthAligned:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/earth-aligned"

            case .preview:
                return "\(self.tempOutputPath)/earth-aligned-previews"
            case .thumbnail:
                return nil
            }
        case .horizon:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/horizon"

            case .preview:
                return "\(self.tempOutputPath)/horizon-previews"
            case .thumbnail:
                return nil
            }
        case .mergedHorizon:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/mergedHorizon"

            case .preview:
                return "\(self.tempOutputPath)/mergedHorizon-previews"
            case .thumbnail:
                return nil
            }
        case .consensusHorizon:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/consensusHorizon"
            case .preview:
                return "\(self.tempOutputPath)/consensusHorizon-previews"
            case .thumbnail:
                return nil
            }
        case .userHorizon:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/horizonReference"
            case .preview:
                return "\(self.tempOutputPath)/horizonReference-previews"
            case .thumbnail:
                return nil
            }
        case .subtraction:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/aligned-subtracted"
            case .preview:
                return "\(self.tempOutputPath)/aligned-subtracted-previews"
            case .thumbnail:
                return nil
            }
        case .blobs:
            switch size {
            case .original:
                return nil
            case .preview:
                return "\(self.tempOutputPath)/blobs-preview"
            case .thumbnail:
                return nil
            }
        case .removeMask:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/paintMask"
            case .preview:
                return "\(self.tempOutputPath)/paintMask-preview"
            case .thumbnail:
                return nil
            }
        case .validation:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/validated-outlier-images"
            case .preview:
                return "\(self.tempOutputPath)/validated-outlier-images-previews"
            case .thumbnail:
                return nil
            }
        case .autoProcessed:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/auto-processed"
            case .preview:
                return "\(self.tempOutputPath)/auto-processed-previews"
            case .thumbnail:
                return nil
            }

        case .autoSelectiveProcessed:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/auto-selective-processed"
            case .preview:
                return "\(self.tempOutputPath)/auto-selective-processed-previews"
            case .thumbnail:
                return nil
            }

        case .selectiveProcessed:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/selective-processed"
            case .preview:
                return "\(self.tempOutputPath)/selective-processed-previews"
            case .thumbnail:
                return nil
            }

        case .dirtyProcessed:
            switch size {
            case .original:
                return "\(self.tempOutputPath)/dirty-processed"
            case .preview:
                return "\(self.tempOutputPath)/dirty-processed-previews"
            case .thumbnail:
                return nil
            }

        case .final:
            switch size {
            case .original:
                return self.outputSequenceDirname
            case .preview:
                return "\(self.tempOutputPath)/final-sequence-previews"
            case .thumbnail:
                return nil
            }
        }
    }

    /// Whether the final output folder is the folder the input frames are read from, by any spelling.
    /// The one definition of the check; a run that would write over its own input must not start.
    public var outputFolderIsInputFolder: Bool {
        guard let final = dirForImage(ofType: .final),
              let original = dirForImage(ofType: .original) else { return false }
        return isSameFileSystemItem(final, original)
    }

    public var outputSequenceDirname: String {
        if let finalOutputDir {
            return finalOutputDir
        } else {
            return "\(self.outputPath)/\(self.basename)"
        }
    }
    
    public var allImageDirnames: [String] {
        var ret: [String] = []
        
        if let dir = self.dirForImage(ofType: .starAligned) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .failedStarAligned) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .failedEarthAligned) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .earthAligned) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .horizon) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .mergedHorizon) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .userHorizon) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .consensusHorizon) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .subtraction) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .validation) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .autoProcessed) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .autoSelectiveProcessed) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .selectiveProcessed) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .dirtyProcessed) { ret.append(dir) }
        if let dir = self.dirForImage(ofType: .final) { ret.append(dir) }
        
        if self.writeFramePreviewFiles {
            if let dir = self.dirForImage(ofType: .original, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .starAligned, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .failedStarAligned, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .earthAligned, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .horizon, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .mergedHorizon, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .userHorizon, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .consensusHorizon, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .subtraction, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .validation, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .blobs, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .removeMask, atSize: .preview) { ret.append(dir) }
        }
        if self.writeFrameThumbnailFiles {
            if let dir = self.dirForImage(ofType: .original, atSize: .thumbnail) { ret.append(dir) }
        }
        if self.writeFrameProcessedPreviewFiles {
            if let dir = self.dirForImage(ofType: .final, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .autoProcessed, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .autoSelectiveProcessed, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .selectiveProcessed, atSize: .preview) { ret.append(dir) }
            if let dir = self.dirForImage(ofType: .dirtyProcessed, atSize: .preview) { ret.append(dir) }
        }
        return ret
    }
}

public enum OutlierLoadingState: Sendable {
    case unloaded
    case loading
    case loaded
}

public struct Callbacks: Sendable {
    
    public var updatable: UpdatableLog?

    public var frameStateChangeCallback: (@Sendable (FrameAirplaneRemover, FrameProcessingState) -> ())?

    public var frameSavingStateChangeCallback: (@Sendable (FrameAirplaneRemover, FrameSavingState, FrameSavingState) -> ())?

    /// Called each time the user's edit changes a frame's decisions (`FrameAirplaneRemover.markAsChanged()`), so that
    /// a client can write them down and queue the frame for saving at once, rather than when the user leaves the frame:
    /// an edit on the last frame touched is otherwise lost to a Close (the daemon does this per edit, in `frameEdited`).
    public var frameEditedCallback: (@Sendable (FrameAirplaneRemover) -> ())?

    public var exisingFrameStateChangeCallback: (@Sendable (Int) -> ())?

    // called for the user to see a frame
    public var frameCheckClosure: (@Sendable (FrameAirplaneRemover) -> ())?

    public var frameOutliersLoadedCallback: (@Sendable (Int, OutlierLoadingState) -> Void)?

    /// Called when star notices something about the machine that the user should know
    /// before it becomes a crash — memory pressure, a footprint past its budget, a
    /// previous run that died.  See `StarWarning`.
    ///
    /// Setting this is not enough on its own: the things that notice these conditions are
    /// process-wide singletons, so call `installWarningHandler()` once after building the
    /// callbacks.  Kept as a field here rather than only as a `StarWarnings` call so that
    /// warnings live alongside every other client hook instead of in a separate mechanism
    /// a client has to know to go looking for.
    public var warningCallback: (@Sendable (StarWarning) -> ())?

    public init() { }

    /// Route `StarWarnings` to `warningCallback`, and record every warning into the current
    /// `RunMarker` so a run that gets killed leaves behind the last thing star noticed.
    ///
    /// Call once per client at startup.  Calling it again replaces the handler, which is
    /// what the gui needs when it opens a different sequence.
    public func installWarningHandler() async {
        let callback = self.warningCallback
        await StarWarnings.shared.set { warning in
            Task { await RunMarkerStore.shared.note(warning: warning) }
            callback?(warning)
        }
        // Installing the handler is also what turns on the source of the most important
        // warning.  Doing it here means a client cannot end up with a handler wired to
        // nothing, which is what happened while memory-pressure monitoring started lazily
        // inside `reserve()`.
        await MemoryMonitor.shared.startMonitoring()
    }
}


extension String {
    /// Returns a sanitized version of the string, replacing shell-unsafe characters with `_`.
    var sanitized: String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/")
        let ret = self.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.reduce("") { $0 + String($1) }
        return ret
    }
}