// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Starts and stops the guest: ikernel linked into the app as a static library
/// (see scripts/build-ikernel-ios.sh and docs/ios-host-port.md), entered
/// through its C entry point on a background thread with the same arguments
/// the Android panel passes (Kernel.boot):
///
///   ikernel --root <home>/root --panel-port 0 --panel-socket <home>/panel.sock
///           --audio-socket <home>/audio.sock --battery-socket <home>/battery.sock
///           --torch-socket <home>/torch.sock [--panel WxH] /sbin/launchd
///
/// The kernel library runs the guest's launchd (pid 1 inside the guest) and
/// forks guest processes in-process; it returns when the guest ends. The
/// panel socket it serves is what PanelClient renders.
final class BootController: ObservableObject {
    @Published private(set) var isBooting = false
    @Published private(set) var isRunning = false
    @Published private(set) var errorMessage: String?

    private let guest: Guest
    private let documents: URL
    private var bootTask: Task<Void, Never>?

    /// The panel socket path for this guest (`<home>/panel.sock`).
    var panelSocketPath: String {
        guest.homeDirectory(documents: documents)
            .appendingPathComponent("panel.sock").path
    }

    init(guest: Guest, documents: URL) {
        self.guest = guest
        self.documents = documents
    }

    /// The argument vector for ikernel, mirroring Kernel.boot's core options.
    var bootArguments: [String] {
        let home = guest.homeDirectory(documents: documents)
        let root = guest.rootDirectory(documents: documents)
        var args: [String] = [
            "--root", root.path,
            "--panel-port", "0",
            "--panel-socket", panelSocketPath,
            "--audio-socket", home.appendingPathComponent("audio.sock").path,
            "--battery-socket", home.appendingPathComponent("battery.sock").path,
            "--torch-socket", home.appendingPathComponent("torch.sock").path,
        ]
        if guest == .mac {
            args += ["--panel", "\(guest.panelWidth)x1080", "--touch-rotate", "0"]
        }
        args.append("/sbin/launchd")
        return args
    }

    /// Boots the guest on a background thread. Requires the firmware installed.
    func boot() {
        guard !isBooting, !isRunning else { return }
        guard guest.isInstalled(documents: documents) else {
            errorMessage = "\(guest.system) is not installed yet."
            return
        }
        let home = guest.homeDirectory(documents: documents)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let args = bootArguments
        isBooting = true
        errorMessage = nil
        bootTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await MainActor.run {
                self.isBooting = false
                self.isRunning = true
            }
            // ikernel's main, linked as a library: runs launchd as the guest's
            // pid 1 and returns when the guest ends.
            // IkernelBridge.c's DoubleAppleIkernelMain takes a classic
            // (argc, argv) pair, like the kernel's own main().
            let exitCode = withCStringArray(args) { argv in
                Int32(DoubleAppleIkernelMain(Int32(args.count), argv))
            }
            await MainActor.run {
                self.isRunning = false
                if exitCode != 0 {
                    self.errorMessage = "The guest ended (ikernel exit \(exitCode))."
                }
            }
        }
    }

    /// Asks the guest to stop. The kernel library has no in-process stop entry
    /// point yet (see the port plan); until it does, stopping is the user's —
    /// the guest ends when its launchd exits or the app is quit.
    func stop() {
        // TODO(ios-host): in-process stop once ikernel exposes one.
    }
}

/// Runs `body` with a null-terminated C argv built from `strings`.
private func withCStringArray<T>(_ strings: [String],
                                  _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) throws -> T) rethrows -> T {
    var cStrings: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    cStrings.append(nil)
    defer { cStrings.forEach { if let p = $0 { free(p) } } }
    return try cStrings.withUnsafeMutableBufferPointer { buf in
        try body(buf.baseAddress!)
    }
}
