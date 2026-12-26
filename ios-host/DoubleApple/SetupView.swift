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
                            if guest.isOTA {
                                Text("Apple TV firmware is downloaded as Apple's full OTA update.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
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
            .fullScreenCover(isPresented: $showPanel) {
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

/// The guest's display. tvOS gets a landscape TV + Siri Remote layout; the
/// other guests retain a direct-touch, full-screen display.
private struct PanelView: View {
    @Binding var frame: PanelFrame?
    let client: PanelClient
    let guest: Guest
    @Environment(\.dismiss) private var dismiss
    @State private var remotePoint = CGPoint(x: 0.5, y: 0.5)

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                if guest == .tv {
                    tvRemoteLayout(in: geometry.size)
                } else {
                    directDisplay(in: geometry.size)
                }
            }
            .ignoresSafeArea()
        }
        .statusBarHidden(guest == .tv)
        .preferredColorScheme(.dark)
    }

    private func tvRemoteLayout(in size: CGSize) -> some View {
        HStack(spacing: 16) {
            display(in: CGSize(width: max(1, size.width - 142), height: size.height), interactive: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(.white.opacity(0.12), lineWidth: 1)
                }

            SiriRemoteView(
                onTrackpadDrag: { delta, began, ended in trackpadMoved(delta, began: began, ended: ended) },
                onSelect: { tap(at: remotePoint) },
                onDirection: { direction in swipe(direction) },
                onMenu: { multiTap(fingers: 2) },
                onTV: { multiTap(fingers: 3) },
                onPlayPause: { tap(at: remotePoint) }
            )
            .frame(width: 110)
            .padding(.trailing, 14)
        }
        .padding(.leading, 14)
        .padding(.vertical, 22)
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(12)
            .accessibilityLabel("Close display")
        }
    }

    private func directDisplay(in size: CGSize) -> some View {
        display(in: size, interactive: true)
            .overlay(alignment: .topLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .padding(12)
                .accessibilityLabel("Close display")
            }
    }

    private func display(in size: CGSize, interactive: Bool) -> some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let frame, let image = Self.cgImage(frame) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: fittedRect(in: proxy.size).width,
                               height: fittedRect(in: proxy.size).height)
                        .contentShape(Rectangle())
                        .position(x: fittedRect(in: proxy.size).midX,
                                  y: fittedRect(in: proxy.size).midY)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(client.isConnected ? "Waiting for the first frame…" : "Connecting to the guest…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if interactive, frame != nil {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(screenDrag(in: proxy.size))
                        .onTapGesture { point in
                            tap(at: normalized(point, in: proxy.size))
                        }
                }
            }
            .clipped()
        }
    }

    private func screenDrag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let point = normalized(value.location, in: size)
                client.sendTouch(phase: .move, id: 1, x: point.x, y: point.y)
            }
            .onEnded { value in
                let point = normalized(value.location, in: size)
                client.sendTouch(phase: .up, id: 1, x: point.x, y: point.y)
            }
    }

    private func fittedRect(in size: CGSize) -> CGRect {
        guard let frame else { return CGRect(origin: .zero, size: size) }
        let scale = min(size.width / CGFloat(frame.width), size.height / CGFloat(frame.height))
        let fitted = CGSize(width: CGFloat(frame.width) * scale, height: CGFloat(frame.height) * scale)
        return CGRect(x: (size.width - fitted.width) / 2,
                      y: (size.height - fitted.height) / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// Converts a point in the view's bounds to the guest's normalized screen coordinates.
    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let rect = fittedRect(in: size)
        guard rect.width > 0, rect.height > 0 else { return remotePoint }
        return CGPoint(x: min(1, max(0, (point.x - rect.minX) / rect.width)),
                       y: min(1, max(0, (point.y - rect.minY) / rect.height)))
    }

    private func trackpadMoved(_ delta: CGSize, began: Bool, ended: Bool) {
        let next = CGPoint(x: min(0.99, max(0.01, remotePoint.x + delta.width * 0.0018)),
                           y: min(0.99, max(0.01, remotePoint.y + delta.height * 0.0018)))
        remotePoint = next
        if began {
            client.sendTouch(phase: .down, id: 1, x: next.x, y: next.y)
        } else {
            client.sendTouch(phase: ended ? .up : .move, id: 1, x: next.x, y: next.y)
        }
    }

    private func tap(at point: CGPoint) {
        client.sendTouch(phase: .down, id: 1, x: point.x, y: point.y)
        client.sendTouch(phase: .up, id: 1, x: point.x, y: point.y)
    }

    private func swipe(_ direction: RemoteDirection) {
        let origin = remotePoint
        let step: CGFloat = 0.085
        let destination: CGPoint
        switch direction {
        case .up: destination = CGPoint(x: origin.x, y: max(0.02, origin.y - step))
        case .down: destination = CGPoint(x: origin.x, y: min(0.98, origin.y + step))
        case .left: destination = CGPoint(x: max(0.02, origin.x - step), y: origin.y)
        case .right: destination = CGPoint(x: min(0.98, origin.x + step), y: origin.y)
        }
        client.sendTouch(phase: .down, id: 1, x: origin.x, y: origin.y)
        client.sendTouch(phase: .move, id: 1, x: destination.x, y: destination.y)
        client.sendTouch(phase: .up, id: 1, x: destination.x, y: destination.y)
        remotePoint = destination
    }

    private func multiTap(fingers: Int) {
        for id in 0..<fingers {
            let offset = CGFloat(id - (fingers - 1) / 2) * 0.025
            client.sendTouch(phase: .down, id: id, x: min(0.98, max(0.02, remotePoint.x + offset)), y: remotePoint.y)
        }
        for id in 0..<fingers {
            let offset = CGFloat(id - (fingers - 1) / 2) * 0.025
            client.sendTouch(phase: .up, id: id, x: min(0.98, max(0.02, remotePoint.x + offset)), y: remotePoint.y)
        }
    }

    static func cgImage(_ frame: PanelFrame) -> UIImage? {
        guard frame.pixels.count == frame.width * frame.height * 4,
              let provider = CGDataProvider(data: frame.pixels as CFData),
              let image = CGImage(width: frame.width, height: frame.height,
                                  bitsPerComponent: 8, bitsPerPixel: 32,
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

private enum RemoteDirection {
    case up, down, left, right
}

/// A compact, Siri Remote-inspired control surface. It emits only touch events,
/// matching the current panel protocol; it does not pretend to provide Siri or
/// Apple TV button events that the guest link cannot yet represent.
private struct SiriRemoteView: View {
    let onTrackpadDrag: (CGSize, Bool, Bool) -> Void
    let onSelect: () -> Void
    let onDirection: (RemoteDirection) -> Void
    let onMenu: () -> Void
    let onTV: () -> Void
    let onPlayPause: () -> Void

    @State private var lastTranslation = CGSize.zero
    @State private var tracking = false

    var body: some View {
        VStack(spacing: 16) {
            Text("REMOTE")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(1.5)
                .foregroundStyle(.white.opacity(0.48))

            ZStack {
                RoundedRectangle(cornerRadius: 31, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.09)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle()
                    .stroke(.white.opacity(0.09), lineWidth: 1)
                    .padding(7)
                Image(systemName: "circle.fill")
                    .font(.system(size: 4))
                    .foregroundStyle(.white.opacity(0.35))
                Text("Touch surface")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.white.opacity(0.42))
                    .offset(y: 34)
            }
            .frame(height: 148)
            .contentShape(RoundedRectangle(cornerRadius: 31, style: .continuous))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let began = !tracking
                    if began {
                        tracking = true
                        lastTranslation = .zero
                    }
                    let delta = CGSize(width: value.translation.width - lastTranslation.width,
                                       height: value.translation.height - lastTranslation.height)
                    lastTranslation = value.translation
                    if abs(delta.width) + abs(delta.height) > 0 {
                        onTrackpadDrag(delta, began, false)
                    }
                }
                .onEnded { _ in
                    onTrackpadDrag(.zero, false, true)
                    tracking = false
                    lastTranslation = .zero
                })
            .onTapGesture(perform: onSelect)
            .accessibilityLabel("Remote touch surface. Swipe to move focus; tap to select.")

            HStack(spacing: 8) {
                remoteButton("menu", title: "Menu", action: onMenu)
                remoteButton("tv", title: "TV", action: onTV)
            }

            Button(action: onPlayPause) {
                Image(systemName: "playpause.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 64, height: 38)
                    .background(.white.opacity(0.09), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play or pause at the current remote position")

            Text("Swipe · tap to select")
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.4))
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 16)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.13), Color(white: 0.055)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).stroke(.white.opacity(0.1), lineWidth: 1)))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }

    private func remoteButton(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if symbol == "tv" {
                    Image(systemName: "tv.fill")
                        .font(.system(size: 12, weight: .semibold))
                } else {
                    Text("MENU")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .tracking(0.4)
                }
            }
            .foregroundStyle(.white.opacity(0.8))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
