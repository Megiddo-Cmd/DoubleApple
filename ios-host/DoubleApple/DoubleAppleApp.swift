// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// DoubleApple: an iOS/iPadOS host app that runs watchOS, macOS, tvOS and HomeView guests.
///
/// This app replaces the Android panel (app/, dev.idroid.panel) as the host. The guest
/// kernel (kernel/, ikernel) and firmware preparation (tools/fwprep) are shared: only the
/// host glue changes. iOS and iPadOS guests were removed; see docs/ios-host-port.md.
@main
struct DoubleAppleApp: App {
    var body: some Scene {
        WindowGroup {
            GuestPickerView()
        }
    }
}
