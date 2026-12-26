import Foundation
import logging

// the TaskMaster tasks of different priorities to be run at the right time
public actor TaskMaster {

    private var highPrioTasks: [TaskEnabler] = []
    private var mediumPrioTasks: [TaskEnabler] = []
    private var lowPrioTasks: [TaskEnabler] = []

    // The running count and the pending lists are both owned by this actor, and
    // neither `register` nor `finished` may suspend between checking for a free
    // slot and acting on it.  A suspension there lets the last running task
    // finish before the new one is queued, which then never gets enabled.
    private(set) var runningCount: UInt = 0
    private let maxConcurrentTasks: UInt
    
    public init(maxConcurrentTasks: UInt) {
        self.maxConcurrentTasks = maxConcurrentTasks
    }
    
    public func register(_ enabler: TaskEnabler) {
        if runningCount < maxConcurrentTasks {
            // let it run right now
            runningCount += 1
            enabler.enable()
        } else {
            // register to run it later
            switch enabler.priority {
            case .userInitiated:
                highPrioTasks.append(enabler)
            case .utility:
                lowPrioTasks.append(enabler)
            case .background:
                lowPrioTasks.append(enabler)
            case .high:
                highPrioTasks.append(enabler)
            case .medium:
                mediumPrioTasks.append(enabler)
            case .low:
                lowPrioTasks.append(enabler)
            default:
                lowPrioTasks.append(enabler)
            }
        }
    }

    func pendingTaskCount() -> Int {
        highPrioTasks.count + 
        mediumPrioTasks.count + 
        lowPrioTasks.count
    }

    // a running task is done, give its slot to the highest priority pending one
    public func finished() {
        guard runningCount > 0 else {
            Log.e("cannot decrement past zero")
            return
        }
        runningCount -= 1

        while runningCount < maxConcurrentTasks, pendingTaskCount() > 0 {
            runningCount += 1
            if !highPrioTasks.isEmpty {
                highPrioTasks.removeFirst().enable()
            } else if !mediumPrioTasks.isEmpty {
                mediumPrioTasks.removeFirst().enable()
            } else {
                lowPrioTasks.removeFirst().enable()
            }
        }
    }
}
