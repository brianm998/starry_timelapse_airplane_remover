// SPDX-License-Identifier: GPL-3.0-or-later

import HorizonReviewKit
import SwiftUI

@main
struct HorizonReviewMain: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    HorizonReviewScene(controller: delegate.controller)
  }
}
