import XCTest
@testable import StarCore

// Every wait here is bounded, so a lost wakeup fails the test instead of
// hanging the suite.
final class TaskMasterTests: XCTestCase {

    private actor Gauge {
        private var running = 0
        private(set) var peak = 0
        private(set) var completed = 0

        func enter() {
            running += 1
            peak = max(peak, running)
        }

        func leave() {
            running -= 1
            completed += 1
        }
    }

    private actor Order {
        private(set) var priorities: [TaskPriority] = []
        func append(_ priority: TaskPriority) { priorities.append(priority) }
    }

    private struct Failure: Error { }

    // many concurrent callers against a small limit, returns the peak and the
    // number of closures that completed
    private func hammer(max: UInt, rounds: Int, callers: Int) async -> (peak: Int, completed: Int) {
        let taskMaster = TaskMaster(maxConcurrentTasks: max)
        let gauge = Gauge()
        let done = expectation(description: "all tasks complete, max \(max)")
        Task {
            for _ in 0..<rounds {
                await withTaskGroup(of: Void.self) { group in
                    for _ in 0..<callers {
                        group.addTask {
                            let task = try? await runThrowingTask(with: taskMaster) {
                                await gauge.enter()
                                await Task.yield()
                                await gauge.leave()
                            }
                            _ = try? await task?.value
                        }
                    }
                }
            }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 60)
        let running = await taskMaster.runningCount
        let pending = await taskMaster.pendingTaskCount()
        XCTAssertEqual(running, 0)
        XCTAssertEqual(pending, 0)
        let peak = await gauge.peak
        let completed = await gauge.completed
        return (peak, completed)
    }

    func testAllTasksCompleteThroughALimitedTaskMaster() async {
        for max: UInt in [1, 2] {
            let result = await hammer(max: max, rounds: 500, callers: 8)
            XCTAssertEqual(result.completed, 500 * 8)
        }
    }

    func testTheLimitIsNeverExceeded() async {
        for max: UInt in [1, 3] {
            let result = await hammer(max: max, rounds: 20, callers: 32)
            XCTAssertLessThanOrEqual(result.peak, Int(max))
        }
    }

    func testPendingTasksAreReleasedByPriority() async {
        let taskMaster = TaskMaster(maxConcurrentTasks: 1)
        await taskMaster.register(TaskEnabler(priority: .medium)) // holds the slot

        let order = Order()
        var waiters: [(TaskPriority, XCTestExpectation)] = []
        for priority: TaskPriority in [.low, .medium, .high] {
            let enabler = TaskEnabler(priority: priority)
            await taskMaster.register(enabler)
            let released = expectation(description: "released \(priority)")
            Task {
                await enabler.wait()
                await order.append(priority)
                released.fulfill()
            }
            waiters.append((priority, released))
        }

        for expected: TaskPriority in [.high, .medium, .low] {
            await taskMaster.finished()
            let released = waiters.first { $0.0 == expected }!.1
            await fulfillment(of: [released], timeout: 10)
        }
        let priorities = await order.priorities
        XCTAssertEqual(priorities, [.high, .medium, .low])

        await taskMaster.finished()
        let running = await taskMaster.runningCount
        XCTAssertEqual(running, 0)
    }

    func testAThrowingTaskFreesItsSlot() async {
        let taskMaster = TaskMaster(maxConcurrentTasks: 1)
        let done = expectation(description: "both tasks ran")
        Task {
            do {
                let task: Task<Void, Error> = try await runThrowingTask(with: taskMaster) {
                    throw Failure()
                }
                try await task.value
                XCTFail("expected the task to throw")
            } catch {
                XCTAssert(error is Failure)
            }
            let next = try? await runThrowingTask(with: taskMaster) { 1 }
            let value = try? await next?.value
            XCTAssertEqual(value, 1)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
        let running = await taskMaster.runningCount
        XCTAssertEqual(running, 0)
    }
}
