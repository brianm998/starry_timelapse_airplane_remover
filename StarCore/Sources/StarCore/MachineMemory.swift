import Foundation

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// How much memory this machine has, as far as star's budgets are concerned.
///
/// The one place every budget reads it: the `MemoryMonitor` ledger, its system floor, the
/// keypoint concurrency limit and the keypoint divisor advice.  `STAR_MEMORY_LIMIT_MB` lowers
/// it, so that a run on a very large machine can be held to less than all of it.
///
/// It is not a hard limit on the process: it sizes what star admits, and memory no
/// reservation covers comes on top.
///
/// It changes how much runs at once and nothing about what is produced, so
/// `Config.resolveAutomaticKeypointDivisor`, which writes a setting into the config, reads
/// the machine's real memory instead.
public enum MachineMemory {

    public static let limitEnvironmentKey = "STAR_MEMORY_LIMIT_MB"

    /// `physical`, or `limitMB` megabytes if that is a positive whole number and smaller.
    public static func budgetBytes(physical: UInt64, limitMB: String?) -> UInt64 {
        guard let limitMB, let megabytes = UInt64(limitMB),
              megabytes > 0, megabytes < UInt64.max / (1024 * 1024)
        else { return physical }
        return min(physical, megabytes * 1024 * 1024)
    }

    /// This machine's, with this process's environment applied.
    public static let budgetBytes: UInt64 = budgetBytes(
      physical: UInt64(ProcessInfo.processInfo.physicalMemory),
      limitMB: ProcessInfo.processInfo.environment[limitEnvironmentKey])
}
