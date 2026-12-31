// SPDX-License-Identifier: GPL-3.0-or-later

import ServiceManagement

public enum LoginItemStatus: Sendable, Equatable {
  case disabled
  case enabled
  /// Registered, but the user has to allow it in System Settings.
  case requiresApproval
}

/// "Open at login". Behind a protocol: `SMAppService` needs a real app bundle and fails in a test process.
@MainActor
public protocol LoginItem {
  var status: LoginItemStatus { get }
  func setEnabled(_ enabled: Bool) throws
}

public struct SystemLoginItem: LoginItem {
  public init() {}

  public var status: LoginItemStatus {
    switch SMAppService.mainApp.status {
    case .enabled: .enabled
    case .requiresApproval: .requiresApproval
    default: .disabled
    }
  }

  public func setEnabled(_ enabled: Bool) throws {
    if enabled {
      try SMAppService.mainApp.register()
    } else {
      try SMAppService.mainApp.unregister()
    }
  }
}
