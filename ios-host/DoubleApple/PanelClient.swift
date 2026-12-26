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
/// guest's home directory. The wire format is hostlink.h's, all little-endian
/// with 16-byte server-to-client headers:
///
///   frame: u32 'IDFB', u32 width, u32 height, u32 sequence, then
///          width * height * 4 bytes of RGBA
///
/// and 20-byte client-to-server records:
///
///   touch: u32 'IDTC', u32 finger, u32 phase (0 down, 1 move, 2 up,
///          3 cancel), f32 x, f32 y (0..1 across the panel, origin top left)
///
/// The other hostlink messages (clock, keyboard LEDs, gamepad, sensors, ...)
/// are skipped by their fixed 16-byte headers; 'IDCB' cursor images carry a
/// pixel payload like 'IDFB' and are read past.
final class PanelClient: NSObject, ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var frameSize: (width: Int, height: Int)?

    /// Called on the main queue for every new frame.
    var onFrame: ((PanelFrame) -> Void)?

    private var fileDescriptor: Int32 = -1
    private var readTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "dev.doubleapple.panel", qos: .userInteractive)

    // hostlink.h magics, as little-endian u32 words.
    private static let frameMagic: UInt32 = 0x4246_4449  // 'IDFB'
    private static let cursorImageMagic: UInt32 = 0x4243_4449  // 'IDCB'
    private static let touchMagic: UInt32 = 0x4354_4449  // 'IDTC'

    /// Connects to the panel socket at `path` (the guest home's panel.sock).
    func connect(path: String) {
        disconnect()
        queue.async { [weak self] in
            guard let self else { return }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8Prefix(103))  // sun_path is 104 bytes on Darwin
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
        var record = Data(capacity: 20)
        record.append(contentsOf: Self.touchMagic.littleEndianBytes)
        record.append(contentsOf: UInt32(id).littleEndianBytes)
        record.append(contentsOf: UInt32(bitPattern: Int32(phase.rawValue)).littleEndianBytes)
        record.append(contentsOf: Float(x).bitPattern.littleEndianBytes)
        record.append(contentsOf: Float(y).bitPattern.littleEndianBytes)
        queue.async { [fd = fileDescriptor] in
            _ = record.withUnsafeBytes { ptr in
                Darwin.write(fd, ptr.baseAddress, record.count)
            }
        }
    }

    enum TouchPhase: Int32 {
        case down = 0, move = 1, up = 2, cancel = 3
    }

    // MARK: - Frames in

    private func readLoop(fd: Int32) async {
        var header = [UInt8](repeating: 0, count: 16)
        while !Task.isCancelled {
            guard readExact(fd: fd, into: &header) else { break }
            let w0 = Self.le32(header, 0), w1 = Self.le32(header, 4)
            let w2 = Self.le32(header, 8), w3 = Self.le32(header, 12)
            switch w0 {
            case Self.frameMagic:
                // 'IDFB': u32 width, u32 height, u32 sequence, then RGBA pixels.
                let w = Int(w1), h = Int(w2)
                guard w > 0, h > 0, w <= 16384, h <= 16384 else { break }
                let byteCount = w * h * 4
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
            case Self.cursorImageMagic:
                // 'IDCB': u32 width, u32 height, u32 sequence, then RGBA pixels
                // (the host shows the cursor itself; read past them).
                let w = Int(w1), h = Int(w2)
                guard w > 0, h > 0, w <= 4096, h <= 4096 else { break }
                var sink = [UInt8](repeating: 0, count: w * h * 4)
                guard readExact(fd: fd, into: &sink) else { break }
            default:
                // Every other server-to-client message is a bare 16-byte
                // header (clock, LEDs, power, sensor rates, cursor position,
                // colour matrix, ...): nothing more to read.
                continue
            }
            _ = w3
        }
        await MainActor.run {
            self.isConnected = false
            self.frameSize = nil
        }
    }

    private static func le32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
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

private extension FixedWidthInteger {
    /// This integer's bytes in little-endian order, as they go on the wire.
    var littleEndianBytes: [UInt8] {
        withUnsafeBytes(of: littleEndian) { Array($0) }
    }
}
