// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Turns the downloaded firmware into the root ikernel boots, by running fwprep
/// in-process: fwprep is linked into the app as a Go c-archive (see
/// scripts/build-fwprep-ios.sh) and driven through its `install` command, whose
/// stdout protocol (`step NAME` / `progress N TOTAL` / `error ...`) is the same
/// one the Android panel parses.
///
/// The install builds `root.new/`; when fwprep reports `step done` and exits 0,
/// the old `root/` is removed and `root.new/` renamed into place, exactly as
/// FirmwareInstall does on Android. An install that stops part way deletes its
/// staging, so a retry starts clean.
final class FirmwareInstaller: ObservableObject {
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var stepIndex: Int = -1
    @Published private(set) var doneUnits: Int64 = 0
    @Published private(set) var errorMessage: String?

    enum Phase { case idle, running, done, failed }

    /// The steps fwprep reports, in order (FirmwareInstall.STEPS).
    static let stepNames = ["system", "cryptex", "cache", "registry", "data"]

    private let guest: Guest
    private let documents: URL
    private var task: Task<Bool, Never>?
    private var stopped = false

    init(guest: Guest, documents: URL) {
        self.guest = guest
        self.documents = documents
    }

    var totalUnits: Int64 { guest.installWeights.reduce(0, +) }

    var progress: Double {
        let total = totalUnits
        guard total > 0 else { return 0 }
        return min(1, Double(doneUnits) / Double(total))
    }

    var currentStepName: String? {
        guard stepIndex >= 0, stepIndex < Self.stepNames.count else { return nil }
        return Self.stepNames[stepIndex]
    }

    func stop() {
        stopped = true
        task?.cancel()
        // The in-process fwprep run notices cancellation between its steps;
        // staging cleanup happens in run()'s tail.
    }

    /// Runs the install to its end; true when the root is in place.
    @discardableResult
    func run() async -> Bool {
        let home = guest.homeDirectory(documents: documents)
        let root = guest.rootDirectory(documents: documents)
        let staging = guest.stagingDirectory(documents: documents)
        let firmwareDir = guest.firmwareDirectory(documents: documents)
        let weights = guest.installWeights

        await MainActor.run {
            self.phase = .running
            self.stepIndex = -1
            self.doneUnits = 0
            self.errorMessage = nil
            self.stopped = false
        }
        let startedAt = Date()

        let result = await Task.detached(priority: .userInitiated) { [weak self] () -> (exit: Int32, lastError: String?, finished: Bool) in
            guard let self else { return (1, "installer gone", false) }
            var base: Int64 = 0
            var finished = false
            var lastError: String?
            var currentStep = -1
            let onLine: (String) -> Void = { line in
                let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                guard let head = parts.first else { return }
                if head == "step", parts.count > 1 {
                    if currentStep >= 0, currentStep < weights.count { base += weights[currentStep] }
                    let name = String(parts[1])
                    currentStep = Self.stepNames.firstIndex(of: name) ?? -1
                    if name == "done" { finished = true }
                    Task { @MainActor in
                        self.stepIndex = currentStep
                        self.doneUnits = base
                    }
                } else if head == "progress", parts.count > 2, currentStep >= 0,
                          let a = Int64(parts[1]) {
                    let totalPart = parts[2].split(separator: " ").first.flatMap { Int64($0) } ?? 0
                    let weight = weights[currentStep]
                    let part: Int64 = currentStep <= 1
                        ? min(a, weight)
                        : (totalPart > 0 ? Int64(Double(weight) * (Double(a) / Double(totalPart))) : 0)
                    let done = base + part
                    Task { @MainActor in self.doneUnits = done }
                } else if head == "error" {
                    lastError = String(line.dropFirst("error".count)).trimmingCharacters(in: .whitespaces)
                }
            }
            let exit = DoubleAppleFwprepRun(
                firmwareDir.path,
                staging.path,
                // fwprep execs this path to run the guest's newfs_apfs for
                // the Data volume. iOS cannot exec a bundled helper (only
                // the signed main executable runs), so the path is the app
                // executable itself; the in-process entry (FwprepBridge /
                // ios_export.go) turns that into the linked ikernel call.
                Bundle.main.executablePath ?? "",
                guest.model,
                home.path,
                onLine)
            return (exit, lastError, finished)
        }.value

        let succeeded = result.exit == 0 && result.finished && !stopped
        if succeeded {
            let fm = FileManager.default
            do {
                if fm.fileExists(atPath: root.path) {
                    try Self.deleteTree(root)
                }
                try fm.moveItem(at: staging, to: root)
                await MainActor.run {
                    self.doneUnits = self.totalUnits
                    self.phase = .done
                }
                return true
            } catch {
                await MainActor.run {
                    self.errorMessage = "Could not put the new system in place: \(error.localizedDescription)"
                    self.phase = .failed
                }
                return false
            }
        }

        // fwprep starts again from an empty staging, so what it unpacked is of
        // no use once it fails: free it, or the storage check counts it
        // against the retry.
        try? Self.deleteTree(staging)
        await MainActor.run {
            if self.stopped {
                self.phase = .idle
            } else {
                self.errorMessage = result.lastError
                    ?? "Firmware preparation failed (exit \(result.exit))."
                self.phase = .failed
            }
        }
        _ = startedAt
        return false
    }

    /// Deletes a file or a tree, not following links (FirmwareInstall.deleteTree).
    static func deleteTree(_ url: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            let contents = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey])
            for child in contents {
                let values = try child.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values.isSymbolicLink == true {
                    try fm.removeItem(at: child)
                } else {
                    try deleteTree(child)
                }
            }
        }
        try fm.removeItem(at: url)
    }
}

/// Entry point into the linked fwprep library (`tools/fwprep`, built as a
/// c-archive by scripts/build-fwprep-ios.sh). Runs
/// `fwprep install -firmware DIR -root DIR -ikernel PATH -device MODEL` with
/// `home` as the working directory, reporting each stdout line to `onLine`.
/// Returns fwprep's exit code.
@_cdecl("DoubleAppleFwprepRun")
func DoubleAppleFwprepRun(
    _ firmware: UnsafePointer<CChar>,
    _ root: UnsafePointer<CChar>,
    _ ikernel: UnsafePointer<CChar>,
    _ device: UnsafePointer<CChar>,
    _ home: UnsafePointer<CChar>,
    _ onLine: @escaping @Sendable (String) -> Void
) -> Int32 {
    // Implemented by the C shim in ios-host/DoubleApple/FwprepBridge.c, which
    // calls the Go archive's exported `DoubleAppleFwprepInstall`.
    return fwprepBridgeRun(firmware, root, ikernel, device, home) { line in
        onLine(line)
    }
}
