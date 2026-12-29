import Foundation
import SwiftUI
import Cocoa
import StarCore
import Semaphore
import logging
import StarCppBridge

// Video rendering and the clean-up offered after it, split out of ImageSequenceViewModel.swift.
// The two stored properties (videoRenderTask, videoRenderToken) stay in the class: extensions cannot hold them.
extension ImageSequenceViewModel {
    private func videoRenderEnded(_ token: UUID) {
        guard token == videoRenderToken else { return }
        videoRenderTask = nil
        isRenderingVideo = false
        videoRenderFraction = 0
        videoRenderSavingCount = 0
    }

    /// Waits for a classification of all frames that is under way, then for every edited frame to be written.
    /// `videoRenderSavingCount` says how many are left, and `progress` moves the bar.
    private func saveEditsBeforeRender(token: UUID, progress: @escaping ProgressCallback) async throws {
        // polled rather than awaited, so that a cancel ends the wait
        while isApplyingDecisionTree { try await Task.sleep(nanoseconds: 50_000_000) }
        try await frameSaveQueue.saveEditsForRender(frames: frames.compactMap { $0.frame },
                                                    stallTimeout: videoRenderSaveStallTimeout) { [weak self] left, total in
            await self?.noteSaving(left, token: token)
            progress(total - left, total, "")
        }
        noteSaving(0, token: token)
    }

    private func noteSaving(_ count: Int, token: UUID) {
        guard token == videoRenderToken else { return }
        videoRenderSavingCount = count
    }

    /// Stops the render that is going, if any: ffmpeg is terminated, and the partial video is removed; an earlier video is kept.
    func cancelVideoRender() {
        videoRenderTask?.cancel()
    }

    /// Renders the processed frames to `filename` in the output folder, the way the cli and the desktop client do
    /// (`VideoExport`): the frames reach ffmpeg as a list of exactly the files the sequence expects, in frame order,
    /// and the run can be cancelled.  `isRenderingVideo` is true for as long as it goes, so Process stays off and
    /// closing the sequence asks first.
    func renderVideo(named filename: String,
                     frameRate: FrameRate,
                     encoder: FFmpegEncoder,
                     pixelFormat: FFmpegPixelFormat,
                     muxer: FFmpegMuxer,
                     resolution: OutputResolution = .original,
                     progress: @escaping ProgressCallback,
                     completion: @escaping @Sendable () -> Void,
                     errorCallback: @escaping @Sendable (Error) -> Void)
    {
        let realConfig = config.config()
        let outputPath = realConfig.outputPath
        let videoPath = "\(outputPath)/\(filename)"
        let sourceFilenames = self.sourceFilenames
        let info = VideoInfo(frameRate: frameRate,
                             codec: realConfig.codec,
                             encoder: encoder,
                             pixelFormat: pixelFormat,
                             muxer: muxer,
                             hasAudio: realConfig.hasAudio,
                             resolution: resolution,
                             color: realConfig.videoColor,
                             lines: realConfig.videoLines)
        let audioDirectory = "\(realConfig.imageSequencePath)/\(realConfig.imageSequenceDirname)"
        let frameDirectory = realConfig.outputSequenceDirname

        videoRenderTask?.cancel()
        cleanupPrompt = nil
        renderedLeftOut = nil
        cleanedUpAfterRender = false
        isRenderingVideo = true
        topViewModel?.menuBarOutcome.runStarted()
        videoRenderFraction = 0
        videoRenderSavingCount = 0
        let token = UUID()
        videoRenderToken = token
        let progress: ProgressCallback = { [weak self] current, total, outputDir in
            if total > 0 {
                let fraction = Double(current) / Double(total)
                Task { @MainActor [weak self] in
                    // A render that was replaced or has ended does not move the next one's bar.
                    guard let self, self.videoRenderToken == token, self.isRenderingVideo else { return }
                    self.videoRenderFraction = fraction
                }
            }
            progress(current, total, outputDir)
        }
        videoRenderTask = Task.detached { [weak self] in
            let listPath = "\(NSTemporaryDirectory())/star-export-\(UUID().uuidString).ffconcat"
            defer { try? FileManager.default.removeItem(atPath: listPath) }
            var outcome: Result<Void, Error> = .success(())
            var missingFrames = 0
            do {
                // An edit is written some seconds after it is made: write them all first, so the video has no old frame.
                try await self?.saveEditsBeforeRender(token: token, progress: progress)

                // A partly processed sequence still renders what it has, as it always did here.
                let found = VideoExport.finalFrames(outputDir: frameDirectory, sourceFilenames: sourceFilenames)
                missingFrames = found.missing.count
                if !found.missing.isEmpty {
                    Log.w("video render: \(found.missing.count) of \(sourceFilenames.count) frames have no output in \(frameDirectory) and are left out")
                }
                guard !found.files.isEmpty else { throw RenderVideoError.noFrames }
                if let refusal = VideoExport.targetRefusal(target: videoPath,
                                                           sourceVideoPath: realConfig.sourceVideoPath,
                                                           inputs: sourceFilenames + found.files) {
                    throw RenderVideoError.targetIsInput(refusal)
                }
                try VideoExport.concatList(files: found.files, frameRate: frameRate)
                  .write(toFile: listPath, atomically: true, encoding: .utf8)

                // What the container will take of the video's own sound: as it is, AAC, Opus, or
                // nothing (see AudioSidecar).  Worked out here, off the main actor, because it asks ffmpeg.
                // Waits first for sound that is still being kept from a video just imported.
                let audio = info.hasAudio
                  ? try await AudioSidecar.planWhenReady(in: audioDirectory, sourceVideoPath: realConfig.sourceVideoPath,
                                                         formatArguments: ["-f", muxer.rawValue], outputExtension: "")
                  : AudioPlan.none("this video has none")

                let frameCount = found.files.count
                try await VideoExport.encodeReplacing(videoPath, muxer: muxer) { partial in
                    try await runCancellableFFmpegWithProgress(
                      arguments: VideoExport.arguments(listPath: listPath, audio: audio, videoInfo: info, outputVideoPath: partial),
                      totalFrames: frameCount,
                      outputFolder: outputPath,
                      progress: progress)
                }
            } catch {
                outcome = .failure(error)
            }
            if case .failure(let error) = outcome {
                if error is CancellationError {
                    Log.i("video render cancelled")
                } else {
                    Log.e("video encoding error: \(error)")
                }
            }
            await self?.videoRenderEnded(token)
            await self?.noteRenderOutcome(outcome)
            if case .success = outcome {
                await self?.offerCleanup(videoPath: videoPath, missingFrames: missingFrames, totalFrames: sourceFilenames.count)
            }
            switch outcome {
            case .success: completion()
            case .failure(let error): errorCallback(error)
            }
        }
    }

    // MARK: - deleting the intermediate files after a render

    /// Asks what deleting would free and puts the question up, unless "Don't ask me again" was chosen or there is nothing to free.
    /// A video that left frames out asks nothing: the sheet says how many instead.
    func offerCleanup(videoPath: String, missingFrames: Int = 0, totalFrames: Int = 0) async {
        renderedVideoPath = videoPath
        renderedLeftOut = missingFrames > 0 ? FramesLeftOut(missing: missingFrames, total: totalFrames) : nil
        guard renderedLeftOut == nil else {
            cleanupPrompt = nil
            return
        }
        let skipped = userPreferences.skipCleanupPromptAfterRender == true
        guard !skipped else { return }
        let cleanup = cleanupInputs(videoPath: videoPath)
        let prompt = await Task.detached {
            IntermediateCleanup.prompt(config: cleanup.config, configPath: cleanup.configPath,
                                       rendered: cleanup.rendered, skipped: false)
        }.value
        cleanupPrompt = prompt
    }

    private func cleanupInputs(videoPath: String) -> (config: Config, configPath: String, rendered: RunCleanup.Rendered) {
        let current = config.config()
        return (current, current.jsonPath(named: config.jsonFilename()),
                RunCleanup.Rendered(videoPath: videoPath, sourceFilenames: sourceFilenames))
    }

    /// The prompt's Keep.
    func keepIntermediateData(dontAskAgain: Bool = false) {
        if dontAskAgain { userPreferences.skipCleanupPromptAfterRender = true }
        cleanupPrompt = nil
    }

    /// The prompt's Delete: stops everything that writes into the folders, deletes what the cli's plan names (`RunCleanup`) and marks the saved
    /// config.  The sequence stays loaded under the render sheet, which says it is deleting and then shows its success view again; closing the
    /// sheet (`finishRenderSheet`) closes the sequence, with no cleaned-up panel.
    @discardableResult
    func deleteIntermediateData() async -> IntermediateCleanup.Outcome? {
        guard let prompt = cleanupPrompt else { return nil }
        cleanupPrompt = nil
        // somebody opened it anyway: before anything is stopped or marked, leave what they are working with
        if SequenceOwnership.otherOwner(folder: config.config().tempOutputPath) != nil {
            topViewModel?.report(error: localized("error.cleanup_sequence_in_use"))
            return nil
        }
        renderedVideoPath = prompt.videoPath
        cleanupInProgress = true
        defer {
            cleanupInProgress = false
            cleanedUpAfterRender = true
        }
        var inputs = cleanupInputs(videoPath: prompt.videoPath)

        // nothing may write into the folders being emptied: the run, the video player, and the extraction of a video's frames
        stopProcessing()
        stopVideo()
        // `stopProcessing` only starts the cancel: wait for it, and for every operation already running (the previews and
        // thumbnails write into the temp folder too), or a file created mid-removal leaves the cleanup partial
        await pendingStop?.value
        await frameGraphBuilder.cancelAllOperationsAndWait(includingPreviews: true)
        if RunCleanup.removesFrames(inputs.config, rendered: inputs.rendered),
           let extracting = frameSource as? VideoFrameSource, !extracting.progress.isComplete {
            await extracting.stopAndWaitForTheWriters()
        }
        await flushSaves()
        // flush gives up after its timeout: do not delete under a save that is still going
        var waited = 0
        while waited < 600 {
            var saving = false
            for frame in frames.compactMap({ $0.frame }) where await frame.savingState() == .saving { saving = true; break }
            if !saving { break }
            if waited == 0 { Log.e("deleteIntermediateData: a frame is still saving after the flush; waiting before deleting") }
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        // the manager's own copy says it too, so a write that lands after this one does not take the mark back
        inputs.config.intermediateDataDeleted = true
        config.update(inputs.config, save: false)
        do { try await config.flush() } catch { Log.e("could not save the config: \(error)") }
        await config.homographyDatabase.close()

        let outcome = await IntermediateCleanup.delete(config: inputs.config, configPath: inputs.configPath, rendered: inputs.rendered)
        if let error = outcome.error {
            topViewModel?.report(error: localized("ui.intermediate_files_delete_failed", error))
        }
        return outcome
    }

    /// Every way the render sheet closes after a render: Dismiss, or Reveal (`reveal`).  After a Delete the sequence cannot be used, so it is
    /// closed too and the start screen shows, with no panel.  The reveal then runs on the next main-actor turn, once the window has changed,
    /// so Finder is the app in front with the video selected.
    func finishRenderSheet(reveal: Bool) {
        let action = AfterRender(deleted: cleanedUpAfterRender, videoPath: renderedVideoPath)
        // a plain Reveal leaves the sheet up; after a Delete there is nothing to go back to
        if !reveal || action.closesSequence { renderVideoSheetShowing = false }
        if action.closesSequence {
            cleanedUpAfterRender = false
            topViewModel?.sequenceWasCleanedUp()
        }
        guard reveal, let path = action.revealPath else { return }
        if action.revealsAfterClose {
            let reveal = revealer
            Task { @MainActor in reveal(path) }
        } else {
            revealer(path)
        }
    }

    /// Latches how a render ended on the menu-bar wand; a cancelled one sets nothing.
    private func noteRenderOutcome(_ outcome: Result<Void, Error>) {
        switch outcome {
        case .success: topViewModel?.menuBarOutcome.runEnded(.finished)
        case .failure(let error):
            if !(error is CancellationError) { topViewModel?.menuBarOutcome.runEnded(.failed) }
        }
    }

    /// Why a render did not start; ffmpeg's own failures are reported as they come.
    enum RenderVideoError: LocalizedError {
        case noFrames
        case targetIsInput(String)
        var errorDescription: String? {
            switch self {
            case .targetIsInput(let message): return message
            case .noFrames: return localized("ui.render_video_no_frames")
            }
        }
    }
}
