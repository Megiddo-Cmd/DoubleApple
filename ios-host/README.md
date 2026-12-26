# DoubleApple iOS host

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

SwiftUI host app for DoubleApple: runs **watchOS, macOS, tvOS and HomeView** guests on
**iOS/iPadOS**. iOS and iPadOS are the host here, not guests.

Open `DoubleApple.xcodeproj` in Xcode (iOS 17+, Swift 5). The app currently shows the
guest picker; booting a guest needs the kernel bridge described in
[`docs/ios-host-port.md`](../docs/ios-host-port.md) — start with the trap spike there.
