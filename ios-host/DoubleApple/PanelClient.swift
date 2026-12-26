// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One frame of the guest's display, as the panel link (kernel/hostlink.h)
/// delivers it: RGBA pixels, top row first.
struct PanelFrame {
    var width: Int
    var height: Int
    var pixels: Data  // RGBA8888, width * height * 4 bytes
}

/// Client of ikernel's panel socket (`--panel-socket`): the guest streams
/// frames here and receives touch from here, over a Unix-domain socket in the
/// guest's home directory. The wire format is hostlink.h's: a 4-byte magic and
/// type, then a type-sized payload; the framebuffer message carries its
/// geometry in the header words.
///
/// This is the iOS host's display/touch bridge: frames become a CGImage for
/// the SwiftUI panel, touches go back as panel messages.
final class PanelClient: NSObject, ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var frameSize: (width: Int, height: Int)?

    /// Called on the main queue for every new frame.
    var onFrame: ((PanelFrame) -> Void)?

    private var fileDescriptor: Int32 = -1
    private var readTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "dev.doubleapple.panel", qos: .userInteractive)

    // hostlink.h message types (see kernel/hostlink.h).
    private static let magic: UInt32 = 0x5041_4C44  // 'PALD' — must match hostlink.h
    private static let msgFramebuffer: UInt32 = 1
    private static let msgTouch: UInt32 = 2
    private static let msgBrightness: UInt32 = 3

    /// Connects to the panel socket at `path` (the guest home's panel.sock).
    func connect(path: String) {
        disconnect()
        queue.async { [weak self] in
            guard let self else { return }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8Prefix(107))  // sun_path is 104 bytes on Darwin
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: bytes.count + 1) { dest in
                    for (i, b) in bytes.enumerated() { dest[i] = CChar(bitPattern: b) }
                    dest[bytes.count] = 0
                }
            }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else { close(fd); return }
            self.fileDescriptor = fd
            Task { @MainActor in
                self.isConnected = true
            }
            self.readTask = Task { [weak self] in
                await self?.readLoop(fd: fd)
            }
        }
    }

    func disconnect() {
        readTask?.cancel()
        readTask = nil
        if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
        Task { @MainActor in
            self.isConnected = false
            self.frameSize = nil
        }
    }

    deinit {
        if fileDescriptor >= 0 { close(fileDescriptor) }
    }

    // MARK: - Touch out

    /// Sends one touch contact. `x`/`y` are 0...1 across the panel.
    func sendTouch(phase: TouchPhase, id: Int, x: Double, y: Double) {
        guard fileDescriptor >= 0 else { return }
        var header: [UInt32] = [Self.magic, Self.msgTouch, UInt32(bitPattern: Int32(phase.rawValue)),
                                UInt32(id), Float(x).bitPattern, Float(y).bitPattern]
        let data = Data(bytes: &header, count: header.count * 4)
        queue.async { [fd = fileDescriptor] in
            _ = data.withUnsafeBytes { ptr in
                Darwin.write(fd, ptr.baseAddress, data.count)
            }
        }
    }

    enum TouchPhase: Int32 {
        case down = 0, move = 1, up = 2
    }

    // MARK: - Frames in

    private func readLoop(fd: Int32) async {
        var header = [UInt8](repeating: 0, count: 16)
        while !Task.isCancelled {
            guard readExact(fd: fd, into: &header) else { break }
            let words = header.withUnsafeBytes { $0.loadUnaligned(as: (UInt32, UInt32, UInt32, UInt32).self) }
            guard words.0 == Self.magic else { break }
            switch words.1 {
            case Self.msgFramebuffer:
                let w = Int(words.2 & 0xFFFF)
                let h = Int((words.2 >> 16) & 0xFFFF)
                let byteCount = Int(words.3)
                guard w > 0, h > 0, byteCount == w * h * 4 else { continue }
                var pixels = Data(count: byteCount)
                let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
                    readExact(fd: fd, into: UnsafeMutableRawBufferPointer(buf))
                }
                guard ok else { break }
                let frame = PanelFrame(width: w, height: h, pixels: pixels)
                await MainActor.run {
                    self.frameSize = (w, h)
                    self.onFrame?(frame)
                }
            case Self.msgBrightness:
                continue  // the panel ignores brightness reports
            default:
                break
            }
        }
        await MainActor.run {
            self.isConnected = false
            self.frameSize = nil
        }
    }

    private func readExact(fd: Int32, into buffer: inout [UInt8]) -> Bool {
        buffer.withUnsafeMutableBytes { readExact(fd: fd, into: $0) }
    }

    private func readExact(fd: Int32, into buffer: UnsafeMutableRawBufferPointer) -> Bool {
        var offset = 0
        while offset < buffer.count {
            let n = Darwin.read(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if n <= 0 { return false }
            offset += n
        }
        return true
    }
}
