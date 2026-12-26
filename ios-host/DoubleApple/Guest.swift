// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The guests DoubleApple runs. Mirrors the Android app's Device enum after the
/// iPhone (iOS) and iPad (iPadOS) entries were removed: only watchOS, macOS, tvOS
/// and HomeView remain. The host itself is iOS/iPadOS.
///
/// Firmware pins (URL, members, sizes, install weights) mirror Device.java exactly:
/// they are the same Apple downloads fwprep expects on disk.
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

    /// The full firmware download (the IPSW, or the OTA update for Apple TV).
    var firmwareURL: URL {
        switch self {
        case .mac:
            return URL(string: "https://updates.cdn-apple.com/2026FallFCS/c202a724-db7e-4d56-917b-110aa0226507/UniversalMac_27.2.1_26B131_Restore.ipsw")!
        case .watch:
            return URL(string: "https://updates.cdn-apple.com/2026FallFCS/fullrestores/142-48899/8300757E-0764-4393-ACB8-F3B486BF7D19/Watch7,1_27.2_24S118_Restore.ipsw")!
        case .tv:
            return URL(string: "https://updates.cdn-apple.com/2026FallFCS/a93d10cd-4d00-446a-9de2-b795e2d4c68e/com_apple_MobileAsset_SoftwareUpdate/e5684ea174d0f327dbd3b8ecb297520eb0aa24f6d6d0a79facce1273800e80b3.aea")!
        case .homeview:
            return URL(string: "https://updates.cdn-apple.com/2026FallFCS/3f1c29a3-3ef4-4b35-b4fd-c3db59a4fe11/HomeAccessory17,1,HomeAccessory17,2_27.3_24V669_Restore.ipsw")!
        }
    }

    /// The firmware archive's whole size (Device.ipswSize). The members are
    /// fetched from their offsets inside this archive with HTTP range
    /// requests; for Apple TV it is the whole OTA file.
    var ipswSize: Int64 {
        switch self {
        case .mac: return 25_595_954_706
        case .watch: return 5_578_255_034
        case .tv: return 4_966_055_936
        case .homeview: return 8_534_079_936
        }
    }

    /// The firmware's members the app downloads, the device tree first, with their
    /// sizes in the archive (Device.members / Device.sizes). For Apple TV the single
    /// member is the whole OTA update.
    var firmwareMembers: [(name: String, size: Int64)] {
        switch self {
        case .mac:
            return [
                ("Firmware/all_flash/DeviceTree.j313ap.im4p", 43_125),
                ("141-12233-179.dmg", 32_865_328),
                ("141-12293-176.dmg.aea", 2_415_919_104),
                ("141-12228-174.dmg.aea", 11_274_289_152),
            ]
        case .watch:
            return [
                ("Firmware/all_flash/DeviceTree.n207sap.im4p", 39_628),
                ("141-08453-168.dmg.aea", 5_033_164_800),
            ]
        case .tv:
            return [
                ("e5684ea174d0f327dbd3b8ecb297520eb0aa24f6d6d0a79facce1273800e80b3.aea", 4_966_055_936),
            ]
        case .homeview:
            return [
                ("Firmware/all_flash/DeviceTree.j490ap.im4p", 48_783),
                ("141-74088-081.dmg.aea", 7_449_083_904),
            ]
        }
    }

    /// Total download size in bytes (sum of the members).
    var downloadTotal: Int64 { firmwareMembers.reduce(0) { $0 + $1.size } }

    /// FirmwareInstall's weights in step order (system, cryptex, cache, registry,
    /// data); the two large ones track bytes fwprep writes.
    var installWeights: [Int64] {
        switch self {
        case .mac: return [18_000_000_000, 6_440_000_000, 10_000_000, 10_000_000, 300_000_000]
        case .watch: return [11_201_016_522, 0, 10_000_000, 10_000_000, 300_000_000]
        case .tv: return [11_990_000_000, 0, 10_000_000, 10_000_000, 300_000_000]
        case .homeview: return [13_322_605_482, 0, 10_000_000, 10_000_000, 300_000_000]
        }
    }

    /// The device tree's file name (the download keeps the base name).
    var deviceTreeFileName: String {
        let first = firmwareMembers.first?.name ?? ""
        return (first as NSString).lastPathComponent
    }

    /// Whether the firmware is an OTA update rather than an IPSW (Apple TV).
    var isOTA: Bool { self == .tv }

    /// Panel width in pixels until the first frame says otherwise (Device.panelWidth).
    var panelWidth: Int {
        switch self {
        case .mac: return 1920
        case .watch: return 352
        case .tv: return 3840
        case .homeview: return 1088
        }
    }

    func homeDirectory(documents: URL) -> URL {
        documents.appendingPathComponent(subdirectory, isDirectory: true)
    }

    /// Where the downloaded firmware members live (`<home>/firmware/`).
    func firmwareDirectory(documents: URL) -> URL {
        homeDirectory(documents: documents).appendingPathComponent("firmware", isDirectory: true)
    }

    /// The booted guest root (`<home>/root/`).
    func rootDirectory(documents: URL) -> URL {
        homeDirectory(documents: documents).appendingPathComponent("root", isDirectory: true)
    }

    /// The staging root an install builds in before it replaces `root/` (`root.new/`).
    func stagingDirectory(documents: URL) -> URL {
        homeDirectory(documents: documents).appendingPathComponent("root.new", isDirectory: true)
    }

    func isInstalled(documents: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: homeDirectory(documents: documents)
                .appendingPathComponent("root/sbin/launchd").path)
    }

    /// Whether every firmware member is downloaded whole (Device/FirmwareDownload.downloaded).
    func isDownloaded(documents: URL) -> Bool {
        firmwareMembers.allSatisfy { member in
            FileManager.default.fileExists(
                atPath: firmwareDirectory(documents: documents)
                    .appendingPathComponent((member.name as NSString).lastPathComponent).path)
        }
    }
}
