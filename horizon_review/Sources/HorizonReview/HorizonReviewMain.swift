// SPDX-License-Identifier: GPL-3.0-or-later

import HorizonReviewKit
import SwiftUI

@main
struct HorizonReviewMain: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var model = AppModel()
  @State private var settings = AppSettings(loginItem: SystemLoginItem())

  var body: some Scene {
    HorizonReviewScene(model: model, settings: settings)
  }
}
