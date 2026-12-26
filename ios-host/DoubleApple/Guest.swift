// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The guests DoubleApple runs. Mirrors the Android app's Device enum after the
/// iPhone (iOS) and iPad (iPadOS) entries were removed: only watchOS, macOS, tvOS
/// and HomeView remain. The host itself is iOS/iPadOS.
enum Guest: String, CaseIterable, Identifiable {
    case mac
    case watch
    case tv
    case homeview

    var id: String { rawValue }

    /// Firmware model identifier, as fwprep's `-device` takes it.
    var model: String {
        switch self {
        case .mac: return "MacBookAir10,1"
        case .watch: return "Watch7,1"
        case .tv: return "AppleTV14,1"
        case .homeview: return "HomeAccessory17,1"
        }
    }

    var name: String {
        switch self {
        case .mac: return "MacBook Air"
        case .watch: return "Apple Watch Series 9"
        case .tv: return "Apple TV 4K"
        case .homeview: return "Apple HomeView"
        }
    }

    var system: String {
        switch self {
        case .mac: return "macOS"
        case .watch: return "watchOS"
        case .tv: return "tvOS"
        case .homeview: return "HomeView Software"
        }
    }

    /// Version/build this fork pins (see Device.java).
    var versionBuild: String {
        switch self {
        case .mac: return "27.2.1 (26B131)"
        case .watch: return "27.2 (24S118)"
        case .tv: return "27.3 (24K312)"
        case .homeview: return "27.3 (24V669)"
        }
    }

    /// Subdirectory of the app's documents directory holding this guest's root,
    /// firmware and logs (files/watch, files/mac, files/tv, files/homeview on Android).
    var subdirectory: String {
        switch self {
        case .mac: return "mac"
        case .watch: return "watch"
        case .tv: return "tv"
        case .homeview: return "homeview"
        }
    }

    /// Free storage the whole installation needs, in bytes (Setup.storageNeededWhole).
    var storageNeeded: Int64 {
        switch self {
        case .mac: return 65_000_000_000
        case .watch: return 24_000_000_000
        case .tv: return 26_000_000_000
        case .homeview: return 29_000_000_000
        }
    }

    /// tvOS and HomeView are the tvOS-family guests.
    var isTVFamily: Bool { self == .tv || self == .homeview }

    func homeDirectory(documents: URL) -> URL {
        documents.appendingPathComponent(subdirectory, isDirectory: true)
    }

    func isInstalled(documents: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: homeDirectory(documents: documents)
                .appendingPathComponent("root/sbin/launchd").path)
    }
}
