// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct ScriptResult: Sendable, Equatable {
  public let status: Int32
  public let output: String
  public let errorOutput: String

  public init(status: Int32, output: String, errorOutput: String) {
    self.status = status
    self.output = output
    self.errorOutput = errorOutput
  }
}

public protocol ScriptRunning: Sendable {
  /// Runs a program with no shell. `environment` is added to the app's own.
  func run(_ executable: String, arguments: [String], environment: [String: String]) async throws -> ScriptResult
}

public struct ScriptRunner: ScriptRunning {
  public init() {}

  public func run(_ executable: String, arguments: [String],
                  environment: [String: String]) async throws -> ScriptResult
  {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result {
          try Self.runBlocking(executable, arguments: arguments, environment: environment)
        })
      }
    }
  }

  private static func runBlocking(_ executable: String, arguments: [String],
                                  environment: [String: String]) throws -> ScriptResult
  {
    let process = Process()
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let output = Pipe(), errors = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = errors
    try process.run()

    // Both pipes are drained while the program runs: a full one would block it for good.
    let group = DispatchGroup()
    let collected = Collected()
    let handle = errors.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async(group: group) {
      collected.data = handle.readDataToEndOfFile()
    }
    let outputData = output.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    process.waitUntilExit()
    return ScriptResult(status: process.terminationStatus,
                        output: String(decoding: outputData, as: UTF8.self),
                        errorOutput: String(decoding: collected.data, as: UTF8.self))
  }

  /// Written by one thread and read only after the group says it is done.
  private final class Collected: @unchecked Sendable {
    var data = Data()
  }
}
