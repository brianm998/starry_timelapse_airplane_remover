import Foundation
#if canImport(Observation)
import Observation
#endif

@MainActor
public let frameGraphViewModel = FrameGraphViewModel()

@MainActor
#if canImport(Observation)
@Observable
#endif
public final class FrameGraphViewModel {

    public var operations: [OperationType: [OperationState: UInt]] = [:]

    /// How many frame graphs have finished being assembled since the sequence was opened.
    ///
    /// `operations` below is filled in as `FrameGraphBuilder` constructs each op, one type
    /// at a time in dependency order, so a type with no operations yet may simply not have
    /// been reached — which is a different thing from a type with nothing to do, and the
    /// two are indistinguishable from the counts alone.  A caller that snapshots this when
    /// its run starts can tell them apart: until the number moves, the plan is still being
    /// worked out.
    ///
    /// Bumped by `build` only, not by `enqueueHorizonRefinement`: a refinement assembles
    /// its own small graph, and letting that count would tell a run in progress that its
    /// plan was final when it was not.
    public private(set) var graphBuildsCompleted: Int = 0

    /// Per step, how many frames of the last graph needed no operation because the work was
    /// already on disk when it was built.
    ///
    /// Without this a resumed run reads as though it were starting from nothing: the counts
    /// above only know about operations, and a sequence that is half finished builds
    /// operations for the half that is left, so a bar over them alone measures the wrong
    /// job.  Added to both ends of a bar it measures the whole one.
    ///
    /// Replaced by each build rather than accumulated, so it always describes the graph
    /// `graphBuildsCompleted` last counted — a reader that already waits for that number to
    /// move needs no separate baseline for this.
    public private(set) var alreadyDone: [OperationType: UInt] = [:]

    /// Progress inside one operation, for a step that is a single op over the whole sequence
    /// (alignment validation) and would otherwise read 0 of 1 and then 1 of 1.  Counted in
    /// frames, or whatever the op's own unit is; when present for a type, the processing
    /// rows measure that step by these instead of by operation counts
    /// (`ProcessingSteps.progress`).  Replaced when the op is made, cleared by `reset`.
    public struct UnitProgress: Equatable, Sendable {
        public var done: Int
        public var total: Int
        public init(done: Int, total: Int) {
            self.done = done
            self.total = total
        }
    }

    public private(set) var units: [OperationType: UnitProgress] = [:]

    public func setUnits(ofType type: OperationType, total: Int) {
        units[type] = UnitProgress(done: 0, total: max(0, total))
    }

    public func advanceUnits(ofType type: OperationType, by count: Int = 1) {
        guard var progress = units[type] else { return }
        progress.done = min(progress.total, progress.done + count)
        units[type] = progress
    }

    public func finishedBuildingGraph(alreadyDone: [OperationType: UInt] = [:]) {
        self.alreadyDone = alreadyDone
        graphBuildsCompleted += 1
    }

    public var numberOfFramesProcessingNow: Int {
        var ret = 0
        for type in OperationType.allCases {
          ret += Int(self.numberOfOperations(ofType: type, in: .running))
        }
        return ret
    }
    
    public func numberOfOperations(
      ofType type: OperationType,
      in state: OperationState
    ) -> UInt {
        if let states = operations[type],
           let count = states[state]
        {
            count
        } else {
            0
        }
    }

    public func reset() {
        operations = [:]
        units = [:]
        alreadyDone = [:]
        graphBuildsCompleted = 0
    }

    public func queuedOperation(ofType type: OperationType) {
        addition(ofType: type, to: .queued)
    }
    
    public func runningOperation(ofType type: OperationType) {
        removal(ofType: type, from: .queued)
        addition(ofType: type, to: .running)
    }
    
    public func doneWithOperation(ofType type: OperationType) {
        removal(ofType: type, from: .running)
        addition(ofType: type, to: .done)
    }

    private func addition(ofType type: OperationType, to state: OperationState) {
        if var states = operations[type] {
            if let numQueued = states[state] {
                states[state] = numQueued+1
            } else {
                states[state] = 1
            }
            operations[type] = states
        } else {
            // make new empty list
            operations[type] = [state: 1]
        }
    }
    
    private func removal(ofType type: OperationType, from state: OperationState) {
        if var states = operations[type] {
            if let numQueued = states[state],
               numQueued > 0
            {
                states[state] = numQueued-1
            } else {
                states[state] = 0
            }
            operations[type] = states
        } else {
            // make new empty list
            operations[type] = [state: 0]
        }
    }
}

