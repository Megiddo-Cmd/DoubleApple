// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The first-run flow for one guest: download the firmware from Apple,
/// prepare it with fwprep, then boot it. Mirrors the Android guide's steps:
/// check the device, download, prepare, boot.
struct SetupView: View {
    let guest: Guest
    var documents: URL

    @Environment(\.dismiss) private var dismiss
    @StateObject private var downloader: FirmwareDownloader
    @StateObject private var installer: FirmwareInstaller
    @StateObject private var boot: BootController
    @State private var panel = PanelClient()
    @State private var frame: PanelFrame?
    @State private var showPanel = false

    init(guest: Guest, documents: URL) {
        self.guest = guest
        self.documents = documents
        _downloader = StateObject(wrappedValue: FirmwareDownloader(guest: guest, documents: documents))
        _installer = StateObject(wrappedValue: FirmwareInstaller(guest: guest, documents: documents))
        _boot = StateObject(wrappedValue: BootController(guest: guest, documents: documents))
    }

    private var installed: Bool { guest.isInstalled(documents: documents) }
    private var downloaded: Bool { FirmwareDownloader.isComplete(guest: guest, documents: documents) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Device", value: guest.name)
                    LabeledContent("System", value: "\(guest.system) \(guest.versionBuild)")
                    LabeledContent("Model", value: guest.model)
                    LabeledContent("Free storage needed", value: Self.byteString(guest.storageNeeded))
                } header: {
                    Text(guest.name)
                }

                if !installed {
                    Section("1. Download firmware") {
                        if downloaded {
                            Label("Firmware downloaded", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            ProgressView(value: Double(downloader.doneBytes),
                                         total: Double(max(1, downloader.totalBytes))) {
                                Text("\(Self.byteString(downloader.doneBytes)) of \(Self.byteString(downloader.totalBytes))")
                                    .font(.caption)
                            }
                            if let error = downloader.errorMessage {
                                Text(error).foregroundStyle(.red).font(.caption)
                            }
                            Button(downloader.isRunning ? "Downloading…" : "Download from Apple") {
                                downloader.start()
                            }
                            .disabled(downloader.isRunning)
                        }
                    }

                    Section("2. Prepare on this device") {
                        if installer.phase == .running {
                            ProgressView(value: installer.progress) {
                                Text(installer.currentStepName.map { "Step: \($0)" } ?? "Preparing…")
                                    .font(.caption)
                            }
                        } else if installer.phase == .done {
                            Label("Prepared", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        if let error = installer.errorMessage {
                            Text(error).foregroundStyle(.red).font(.caption)
                        }
                        Button(installer.phase == .failed ? "Retry preparation" : "Prepare") {
                            Task { await installer.run() }
                        }
                        .disabled(!downloaded || installer.phase == .running)
                    }
                }

                Section("3. Boot") {
                    if boot.isRunning || boot.isBooting {
                        Label("Running", systemImage: "play.circle.fill")
                            .foregroundStyle(.green)
                        Button("Show display") { showPanel = true }
                        Button("Stop", role: .destructive) { boot.stop() }
                    } else {
                        Button("Boot \(guest.system)") {
                            boot.boot()
                            panel.connect(path: boot.panelSocketPath)
                            showPanel = true
                        }
                        .disabled(!installed)
                    }
                    if let error = boot.errorMessage {
                        Text(error).foregroundStyle(.red).font(.caption)
                    }
                    if !installed {
                        Text("Download and prepare the firmware first. The first boot takes a few minutes at the Apple logo, like setting up a newly restored device.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(guest.system)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(isPresented: $showPanel) {
                PanelView(frame: $frame, client: panel, guest: guest)
                    .onAppear {
                        panel.onFrame = { f in frame = f }
                    }
            }
            .onDisappear {
                downloader.stop()
                installer.stop()
            }
        }
    }

    static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// The guest's display: the latest panel frame, with touch sent back to the
/// guest as panel messages.
private struct PanelView: View {
    @Binding var frame: PanelFrame?
    let client: PanelClient
    let guest: Guest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let frame, let image = Self.cgImage(frame) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let size = frameSize(value)
                                    client.sendTouch(phase: .move, id: 1,
                                                     x: Double(value.location.x / max(1, size.width)),
                                                     y: Double(value.location.y / max(1, size.height)))
                                }
                                .onEnded { value in
                                    let size = frameSize(value)
                                    client.sendTouch(phase: .up, id: 1,
                                                     x: Double(value.location.x / max(1, size.width)),
                                                     y: Double(value.location.y / max(1, size.height)))
                                }
                        )
                        .onTapGesture { location in
                            let size = frameSize(location)
                            client.sendTouch(phase: .down, id: 1,
                                             x: Double(location.x / max(1, size.width)),
                                             y: Double(location.y / max(1, size.height)))
                            client.sendTouch(phase: .up, id: 1,
                                             x: Double(location.x / max(1, size.width)),
                                             y: Double(location.y / max(1, size.height)))
                        }
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(client.isConnected ? "Waiting for the first frame…" : "Connecting to the guest…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(guest.system)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func frameSize(_ value: DragGesture.Value) -> CGSize {
        guard let frame else { return .zero }
        return CGSize(width: frame.width, height: frame.height)
    }

    private func frameSize(_ point: CGPoint) -> CGSize {
        guard let frame else { return .zero }
        return CGSize(width: frame.width, height: frame.height)
    }

    static func cgImage(_ frame: PanelFrame) -> UIImage? {
        guard frame.pixels.count == frame.width * frame.height * 4,
              let provider = CGDataProvider(data: frame.pixels as CFData),
              let image = CGImage(width: frame.width, height: frame.height,
                                  bitsPerComponent: 8, bitsPerSecond: 32,
                                  bytesPerRow: frame.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else {
            return nil
        }
        return UIImage(cgImage: image)
    }
}
