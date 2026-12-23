import Foundation
import StarCore

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/**
 var tasks: [Task<ValueDistribution,Never>] = []
 let task = await runTask() {
 // do something
 return valueDistribution 
 }
 tasks.append(task)
 for task in tasks {
 let response = await task.value
 // handle each response
 }
 */
func runTask<Type>(at priority: TaskPriority = .medium,
                          with taskMaster: TaskMaster = defaultTaskMaster,
                          _ closure: @escaping @Sendable () async -> Type) async -> Task<Type,Never>
{
    let enabler = TaskEnabler(priority: priority)
    await taskMaster.register(enabler)
    await enabler.wait()
    return Task<Type,Never> {
        let ret = await closure() // run closure in separate task
        await taskMaster.numberRunning.decrement()
        return ret
    }
}

// a wrapper around the ThrowingTaskGroup that has keeps too many tasks from
// running concurrently

actor LimitedTaskGroup<T> where T: Sendable {
    var tasks: [Task<T,Never>] = []
    var iterator = 0

    let taskPriority: TaskPriority
    let taskMaster: TaskMaster
    
    init(at taskPriority: TaskPriority, with taskMaster: TaskMaster) {
        self.taskPriority = taskPriority
        self.taskMaster = taskMaster
    }

    func next() async ->  T? {
        if iterator >= tasks.count { return nil }
        iterator += 1
        return await tasks[iterator].value
    }

    func forEach(_ closure: (T) -> Void) async {
        for task in tasks { closure(await task.value) }
    }
    
    func waitForAll() async {
        for task in tasks { _ = await task.value }
    }

    func addTask(closure: @escaping @Sendable () async -> T) async {
        tasks.append(await runTask(at: taskPriority, with: taskMaster, closure))
    }
}

/* 
func example() async {
    await withLimitedTaskGroup(of: Void.self) { taskGroup in
        for i in (0..<200) {
            await taskGroup.addTask() {
                doSomething()
            }
        }
        await taskGroup.waitForAll()
    }
}
 */


func withLimitedTaskGroup<ChildTaskResult, GroupResult>(
  of childTaskResultType: ChildTaskResult.Type,
  at taskPriority: TaskPriority = .high,
  with taskMaster: TaskMaster = defaultTaskMaster,
  returning returnType: GroupResult.Type = GroupResult.self,
  body: (inout LimitedTaskGroup<ChildTaskResult>) async -> GroupResult
) async -> GroupResult where ChildTaskResult : Sendable
{
    var limitedTaskGroup: LimitedTaskGroup<ChildTaskResult> =
      LimitedTaskGroup(at: taskPriority, with: taskMaster)
    return await body(&limitedTaskGroup)
}
