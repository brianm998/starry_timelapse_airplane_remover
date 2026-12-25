import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

public final class UpdatableLogHandler: LogHandler {
    public func log(message: String,
                    at fileLocation: String,
                    with data: LogData?,
                    at logLevel: Log.Level,
                    logTime: TimeInterval)
    {
        Task.detached {
            var logMessage = ""
            if let data {
                logMessage = "\(logLevel.emo) \(logLevel) | \(fileLocation): \(message) | \(data.description)"
            } else {
                logMessage = "\(logLevel.emo) \(logLevel) | \(fileLocation): \(message)"
            }        

            await self.updatable.logEvent(name: "\(logTime)",
                                          message: logMessage,
                                          value: logTime) // XXX fix this, lots of errors at the bottom obscure the other data, better to have errors and warnings above the other data
        }
    }
    
    public let level: Log.Level
    let updatable: UpdatableLog
    
    public init(_ updatable: UpdatableLog) {
        //self.level = .warn
        self.level = .error
        self.updatable = updatable
    }
}

public actor UpdatableProgressMonitor {
    let numberOfFrames: Int
    let config: Config
    let callbacks: Callbacks
    let numConcurrentRenders: Int
    let padding: String
    var operations: [OperationType: [OperationState: UInt]] = [:]

    public init(frameCount: Int,
                numConcurrentRenders: Int,
                config: Config,
                callbacks: Callbacks)
    {
        self.numberOfFrames = frameCount
        self.numConcurrentRenders = numConcurrentRenders
        self.config = config
        self.callbacks = callbacks
        
        var padding = ""
        if self.numConcurrentRenders < config.progressBarLength {
            padding = String(repeating: " ", count: (config.progressBarLength - self.numConcurrentRenders))
        }
        self.padding = padding
        Task.detached {
            await self.startLoop()
        }
    }

    private func startLoop() {
        Task.detached {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await self.redraw()
            await self.startLoop()
        }
    }

    public func operationsChange(
      _ operations: [OperationType: [OperationState: UInt]]
    ) async {
        self.operations = operations
        await redraw()
    }
    
    func progressLine(for operationType: OperationType) -> (() async -> Void)?
    {
        if let states = operations[operationType],
           let updatable = callbacks.updatable
        {
            let myValue = self.value
            self.value += 1

            var done: UInt = 0
            if let doneValue = states[.done] {
                done = doneValue
            }
            
            let progress =
              Double(done) /
              Double(self.numberOfFrames)

            return {
                await updatable.log(name: "operation \(operationType.rawValue)",
                                    message: self.padding + progressBar(length: self.numConcurrentRenders,
                                                                     progress: progress) +
                                      " " + localized("progress.frames_in_operation",
                                                      done, operationType.logName),
                                     value: myValue)
            }
        }
        return nil
    }
    
    var value: Double = 0
    func redraw() async {

        guard let updatable = callbacks.updatable else { return }

        var updates: [() async -> Void] = []

        value = 0

        let rows: [OperationType] = [.horizon, .mergedHorizon, .starKeypoints, .earthKeypoints,
                                     .starHomography, .earthHomography, .horizonConsensus,
                                     .outliers, .merge]
        for row in rows {
            if let update = progressLine(for: row) {
                updates.append(update)
            }
        }

        // All the rows are refreshed under one batch and drawn once. Each `log` used to sort and
        // redraw the entire display, so refreshing n rows drew it n times.
        let _updates = updates
        await updatable.beginBatch()
        for update in _updates { await update() }
        await updatable.endBatch()
    }
}


extension OperationType {
    /// What the progress bar for this operation says, after the frame count.
    ///
    /// `alignmentValidation` deliberately has no text and no key — it has never had one, and an
    /// empty entry in the catalogue would be flagged by `LocalizationTests` as an untranslated
    /// string rather than as the intentional blank it is.
    var logName: String {
        switch self {
        case .preview:
            localized("operation.preview")
        case .horizon:
            localized("operation.horizon")
        case .mergedHorizon:
            localized("operation.merged_horizon")
        case .starKeypoints:
            localized("operation.star_keypoints")
        case .earthKeypoints:
            localized("operation.earth_keypoints")
        case .starHomography:
            localized("operation.star_homography")
        case .earthHomography:
            localized("operation.earth_homography")
        case .alignmentValidation:
            ""
        case .horizonConsensus:
            localized("operation.horizon_consensus")
        case .outliers:
            localized("operation.outliers")
        case .merge:
            localized("operation.merge")
        }
    }
}
