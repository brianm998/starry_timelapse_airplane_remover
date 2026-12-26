import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/*

 problems:

  - line split on real lines can split them when it shoudln't
 
 */

// load and process all blobs for a frame, using a defined sequence of steps
//
// Shared by every frame using the custom type, and edited by the gui and the daemon while they
// run, so its steps and disabled flags are only read and written under `stateLock`.
public class CustomBlobProcessor: AbstractBlobProcessor {

    private var shouldDisable: [Bool]?
    
    override public var description: String {
        "The Custom Blob Processor allows the user to first copy an existing blob processing step, and then modify all of the parameters that are used to determine how it works."
    }
    
    public func copySteps(from other: AbstractBlobProcessor) {
        let steps = other.steps
        stateLock.withLock {
            self.steps = steps
            // the flags belong to the old steps' positions
            shouldDisable = nil
        }
    }

    public override init() {
        super.init()
        do {
            try self.readStepsFromFile()
        } catch {
            Log.e("couldn't read steps from file: \(error)")
        }
    }

    override internal func stepsToRun() -> [BlobProcessingType] {
        stateLock.withLock {
            steps.enumerated().filter { !isDisabled(atIndex: $0.offset) }.map(\.element)
        }
    }
    
    private func readStepsFromFile() throws {
        let config_url = NSURL(fileURLWithPath: self.jsonFilename, isDirectory: false) as URL
        let config_data = try Data(contentsOf: config_url)
        self.steps = try Self.decodeSteps(from: config_data)
    }

    /// The saved steps, leaving out `linearBlobExtender`: an older version may have saved it. It never
    /// changed a blob, so dropping it keeps the rest of the user's steps and the same result.
    static func decodeSteps(from data: Data) throws -> [BlobProcessingType] {
        try JSONDecoder().decode([SavedStep].self, from: data).compactMap(\.step)
    }

    private struct SavedStep: Decodable {
        let step: BlobProcessingType?

        private struct Name: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: any Decoder) throws {
            let names = try decoder.container(keyedBy: Name.self).allKeys.map(\.stringValue)
            step = names == ["linearBlobExtender"] ? nil : try BlobProcessingType(from: decoder)
        }
    }
    
    /// `~/.star_custom_processor_steps.json`; under the App Sandbox the home directory is the app's container.
    private var jsonFilename: String {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
          .appendingPathComponent(".star_custom_processor_steps.json").path
    }

    /// Whether the step at `index` has been told to be skipped.
    public func isDisabled(atIndex index: Int) -> Bool {
        stateLock.withLock {
            guard let shouldDisable, index >= 0, index < shouldDisable.count else { return false }
            return shouldDisable[index]
        }
    }

    /// Tell the step at `index` to be skipped, or not. For a caller with no step's arguments to hand (a client of the daemon).
    public func setDisabled(_ value: Bool, atIndex index: Int) {
        stateLock.withLock {
            var local: [Bool] = shouldDisable ?? [Bool](repeating: false, count: self.steps.count)
            guard index >= 0, index < local.count else { return }
            local[index] = value
            shouldDisable = local
        }
    }

    public func shouldDisable<T>(_ argsToUpdate: any Argable<T>, _ value: Bool, _ stepIndex: Int) {
        setDisabled(value, atIndex: stepIndex)
    }
    
    public func saveStepsToFile() {

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]

        let fullPath = self.jsonFilename

        // under the lock, so two saves cannot finish in the wrong order
        stateLock.withLock {
            do {
                let jsonData = try encoder.encode(self.steps)

                Log.i("creating \(fullPath)")
                // atomic: a crash part way leaves the old file, not a missing one
                try jsonData.write(to: URL(fileURLWithPath: fullPath), options: .atomic)
                Log.i("created \(fullPath)")
            } catch {
                Log.e("failed to create \(fullPath): \(error)")
            }
        }
    }
    
    public func doubleUpdate<T>(_ argsToUpdate: any Argable<T>, _ argType: T, _ value: Double, _ stepIndex: Int) {
        stateLock.withLock {
            guard steps.indices.contains(stepIndex) else { return }
            let currentStep = steps[stepIndex]
        
            switch currentStep {
            case .compactBlobIds:
                break
            
            case .findBlobs(let args):
                if let argType = argType as? BlobFinder.Args.ArgType,
                   let updatedArgs = args.doubleUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .findBlobs(updatedArgs)
                    saveStepsToFile()
                }
            
            case .applyUserSlices:
                break
            
            case .smallBlobRemover(let args):
                if let argType = argType as? SmallBlobRemover.Args.ArgType,
                   let updatedArgs = args.doubleUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .smallBlobRemover(updatedArgs)
                    saveStepsToFile()
                }

            case .blobDupeCheck(_):
                break

            case .linearBlobConnector(let args):
                if let argType = argType as? LinearBlobConnector.Args.ArgType,
                   let updatedArgs = args.doubleUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .linearBlobConnector(updatedArgs)
                    saveStepsToFile()
                }

            case .blobLineTrim(let args):
                if let argType = argType as? BlobLineTrim.Args.ArgType,
                   let updatedArgs = args.doubleUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .blobLineTrim(updatedArgs)
                    saveStepsToFile()
                }

            case .save(_):
                break

            case .frameState(_):
                break

            case .houghLineMatrixBlobConnector(let args):
                if let argType = argType as? HoughLineMatrixBlobConnector.Args.ArgType,
                   let updatedArgs = args.doubleUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .houghLineMatrixBlobConnector(updatedArgs)
                    saveStepsToFile()
                }
            }
        }
    }

    /// Set an integer parameter of a step; false when the step does not take that value, and then nothing changes.
    @discardableResult
    public func intUpdate<T>(_ argsToUpdate: any Argable<T>, _ argType: T, _ value: Int, _ stepIndex: Int) -> Bool {
        return stateLock.withLock {
            guard steps.indices.contains(stepIndex) else { return false }
            let currentStep = steps[stepIndex]
            switch currentStep {
            case .compactBlobIds:
                break
            
            case .findBlobs(let args):
                if let argType = argType as? BlobFinder.Args.ArgType,
                   let updatedArgs = args.intUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .findBlobs(updatedArgs)
                    saveStepsToFile()
                    return true
                }
            
            case .applyUserSlices:
                break
  
            case .smallBlobRemover(let args):
                if let argType = argType as? SmallBlobRemover.Args.ArgType,
                   let updatedArgs = args.intUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .smallBlobRemover(updatedArgs)
                    saveStepsToFile()
                    return true
                }
            
            case .blobDupeCheck(_):
                break

            case .linearBlobConnector(let args):
                if let argType = argType as? LinearBlobConnector.Args.ArgType,
                   let updatedArgs = args.intUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .linearBlobConnector(updatedArgs)
                    saveStepsToFile()
                    return true
                }

            case .blobLineTrim(let args):
                if let argType = argType as? BlobLineTrim.Args.ArgType,
                   let updatedArgs = args.intUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .blobLineTrim(updatedArgs)
                    saveStepsToFile()
                    return true
                }

            case .save(_):
                break

            case .frameState(_):
                break

            case .houghLineMatrixBlobConnector(let args):
                if let argType = argType as? HoughLineMatrixBlobConnector.Args.ArgType,
                   let updatedArgs = args.intUpdate(for: argType, value: value)
                {
                    steps[stepIndex] = .houghLineMatrixBlobConnector(updatedArgs)
                    saveStepsToFile()
                    return true
                }
            }
            return false
        }
    }
}
