// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What the stores of `review.py`'s listings share: how to ask it, and reading its JSON without trusting it.
enum ReviewListing {
  /// Why a listing could not be had. The store keeps what it had.
  struct Failure: Error, Equatable {
    let reason: String
  }

  /// `review.py <command> --json`'s output.
  static func run(_ command: String, runner: any ScriptRunning, checkout: String, corpus: String) async throws -> String {
    let result: ScriptResult
    do {
      result = try await runner.run(AppController.python,
                                    arguments: [checkout + "/" + AppSettings.reviewScript, command, "--json"],
                                    environment: ["STAR_HORIZON_CORPUS": corpus])
    } catch {
      throw Failure(reason: "Could not run the \(command) command: \(error.localizedDescription)")
    }
    guard result.status == 0 else {
      let text = result.errorOutput.isEmpty ? result.output : result.errorOutput
      let last = text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
      throw Failure(reason: "The \(command) command exited \(result.status)" + (last.map { ": " + $0 } ?? "."))
    }
    return result.output
  }

  /// The answer as an object of schema 1.
  static func object(_ output: String) throws -> JSONFields {
    guard let value = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
          value["schema"] as? Int == 1
    else { throw Failure(reason: "review.py did not answer with a listing this app can read.") }
    return JSONFields(value)
  }
}

/// A JSON object read field by field: what is missing or of another type is nil or empty.
struct JSONFields {
  private let values: [String: Any]

  init(_ values: [String: Any]) {
    self.values = values
  }

  func string(_ key: String) -> String? { values[key] as? String }
  func int(_ key: String) -> Int? { values[key] as? Int }
  func bool(_ key: String) -> Bool { values[key] as? Bool ?? false }
  func strings(_ key: String) -> [String] { (values[key] as? [Any])?.compactMap { $0 as? String } ?? [] }

  /// nil when `key` is not a list; entries that are not objects are dropped.
  func objects(_ key: String) -> [JSONFields]? {
    (values[key] as? [Any])?.compactMap { ($0 as? [String: Any]).map(JSONFields.init) }
  }
}
