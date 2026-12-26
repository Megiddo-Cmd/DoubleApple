// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Downloads one guest's firmware members from Apple's servers, resuming where a
/// stopped download left off. Port of the Android panel's FirmwareDownload +
/// FirmwareRange: the IPSW (a zip archive) is read from its end — the central
/// directory gives each member's offset in the archive — and only the members
/// the guest needs are fetched, with HTTP range requests in 32 MiB chunks at
/// their archive offsets. Each chunk is recorded in a `.part.chunks` sidecar so
/// an interrupted download loses at most the chunks under way; a member is
/// promoted to its final name only after its CRC (the zip's) checks out, and a
/// deflated member is inflated first (the device tree and the Mac's App
/// cryptex are stored deflated). Where Apple has only an OTA update (Apple
/// TV), the one member is the whole file, fetched from offset 0.
final class FirmwareDownloader: NSObject, ObservableObject {
    @Published private(set) var doneBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var isRunning = false
    @Published private(set) var errorMessage: String?

    private let guest: Guest
    private let documents: URL
    private var task: Task<Void, Never>?
    private var cancelled = false

    /// A member is fetched in chunks of this size (FirmwareDownload.CHUNK).
    private static let chunkSize: Int64 = 32 << 20
    /// Members larger than this are never accepted deflated (FirmwareDownload.fetch).
    private static let maxDeflatedSize: Int64 = 256 << 20

    init(guest: Guest, documents: URL) {
        self.guest = guest
        self.documents = documents
        super.init()
        totalBytes = guest.downloadTotal
        doneBytes = Self.bytesOnDisk(guest: guest, documents: documents)
    }

    // MARK: - Paths

    private var firmwareDir: URL { guest.firmwareDirectory(documents: documents) }
    private func fileURL(_ member: String) -> URL {
        firmwareDir.appendingPathComponent((member as NSString).lastPathComponent)
    }
    private func partURL(_ member: String) -> URL {
        URL(fileURLWithPath: fileURL(member).path + ".part")
    }
    private func chunksURL(_ member: String) -> URL {
        URL(fileURLWithPath: fileURL(member).path + ".part.chunks")
    }
    private func inflatedURL(_ member: String) -> URL {
        URL(fileURLWithPath: partURL(member).path + ".inflated")
    }

    // MARK: - On-disk accounting

    /// How many bytes, from its start, of each chunk of a member's `.part` are there.
    /// A `.part` without a list is one written from its start, as far as its length.
    private static func chunksGot(part: URL, list: URL, size: Int64) -> [Int64] {
        let fm = FileManager.default
        let count = Int((size + chunkSize - 1) / chunkSize)
        var got = [Int64](repeating: 0, count: count)
        guard let have = (try? fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value,
              have <= size else { return got }
        guard let text = try? String(contentsOf: list, encoding: .ascii) else {
            for i in 0..<count {
                got[i] = max(0, min(chunkSize(size: size, i: i), have - Int64(i) * chunkSize))
            }
            return got
        }
        // Only lines ended by a newline: one cut short by the app ending says
        // more than is there. What it was about is fetched again.
        let complete = text.prefix(through: "\n")
        for line in complete.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = String(line)
            let plus = s.firstIndex(of: "+")
            let head = plus.map { String(s[..<$0]) } ?? s
            guard let i = Int(head), i >= 0, i < count else { continue }
            let n: Int64
            if let plus {
                guard let v = Int64(s[s.index(after: plus)...]) else { continue }
                n = v
            } else {
                n = chunkSize(size: size, i: i)
            }
            guard n >= 0, n <= chunkSize(size: size, i: i) else { continue }
            // A progress record cannot vouch for bytes past a truncated part.
            got[i] = max(got[i], min(n, have - Int64(i) * chunkSize))
        }
        return got
    }

    private static func chunkSize(size: Int64, i: Int) -> Int64 {
        min(size, (Int64(i) + 1) * chunkSize) - Int64(i) * chunkSize
    }

    private static func bytesOnDisk(guest: Guest, documents: URL) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for member in guest.firmwareMembers {
            let base = guest.firmwareDirectory(documents: documents)
                .appendingPathComponent((member.name as NSString).lastPathComponent)
            if fm.fileExists(atPath: base.path) {
                total += member.size
            } else {
                total += chunksGot(
                    part: URL(fileURLWithPath: base.path + ".part"),
                    list: URL(fileURLWithPath: base.path + ".part.chunks"),
                    size: member.size).reduce(0, +)
            }
        }
        return total
    }

    /// Whether every member is present whole.
    static func isComplete(guest: Guest, documents: URL) -> Bool {
        guest.isDownloaded(documents: documents)
    }

    // MARK: - Download

    func start() {
        guard !isRunning else { return }
        cancelled = false
        errorMessage = nil
        isRunning = true
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.run()
                if !self.cancelled {
                    await MainActor.run { self.isRunning = false }
                }
            } catch {
                await MainActor.run {
                    self.isRunning = false
                    if !self.cancelled {
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    func stop() {
        cancelled = true
        task?.cancel()
        isRunning = false
    }

    private func run() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: firmwareDir, withIntermediateDirectories: true)
        doneBytes = Self.bytesOnDisk(guest: guest, documents: documents)
        // The plan reads the archive's end first, so a wrong archive fails in
        // seconds, not after gigabytes.
        let plan = try await makePlan()
        for member in plan {
            if cancelled || Task.isCancelled { return }
            try await fetch(member)
        }
    }

    // MARK: - The archive plan (FirmwareRange)

    /// One member to fetch: where its compressed bytes are in the archive.
    private struct MemberPlan {
        var name: String
        var method: Int        // 0 stored, 8 deflated
        var crc: UInt32        // or Self.noCRC
        var size: Int64        // inflated size
        var compressedSize: Int64
        var dataOffset: Int64  // offset of the compressed bytes in the archive
    }
    private static let noCRC: UInt32 = .max

    private func makePlan() async throws -> [MemberPlan] {
        if guest.isOTA {
            // An encrypted Apple Archive, fetched whole from offset 0; fwprep
            // checks all of it as it reads it.
            let head = try await rangeGet(0, 4)
            guard String(decoding: head, as: UTF8.self) == "AEA1" else {
                throw FirmwareError.failed("not an encrypted Apple Archive")
            }
            let member = guest.firmwareMembers[0]
            return [MemberPlan(name: member.name, method: 0, crc: Self.noCRC,
                               size: guest.ipswSize, compressedSize: guest.ipswSize,
                               dataOffset: 0)]
        }
        let tailFrom = max(Int64(0), guest.ipswSize - 65_536)
        let tail = try await rangeGet(tailFrom, Int(guest.ipswSize - tailFrom))
        guard let eocd = Self.findEOCD(tail) else {
            throw FirmwareError.failed("not a zip archive")
        }
        var cdSize = Int64(Self.le32(tail, eocd + 12))
        var cdOffset = Int64(Self.le32(tail, eocd + 16))
        if cdOffset == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF {
            // ZIP64: its locator just before the end record gives its own end record.
            let loc = eocd - 20
            guard loc >= 0, Self.le32(tail, loc) == 0x0706_4B50 else {
                throw FirmwareError.failed("no ZIP64 end record")
            }
            let z = Int64(Self.le64(tail, loc + 8))
            let rec = try await rangeGet(z, 56)
            guard rec.count >= 56, Self.le32(rec, 0) == 0x0606_4B50 else {
                throw FirmwareError.failed("bad ZIP64 end record")
            }
            cdSize = Int64(Self.le64(rec, 40))
            cdOffset = Int64(Self.le64(rec, 48))
        }
        guard cdSize > 0, cdSize <= (16 << 20), cdOffset >= 0,
              cdOffset <= guest.ipswSize, cdSize <= guest.ipswSize - cdOffset else {
            throw FirmwareError.failed("central directory outside archive")
        }
        let cd = try await rangeGet(cdOffset, Int(cdSize))
        let wanted = Set(guest.firmwareMembers.map { $0.name })
        let entries = try Self.parseCentralDirectory(cd, archiveSize: guest.ipswSize, wanted: wanted)
        var plan: [MemberPlan] = []
        var seen = Set<String>()
        for entry in entries {
            guard let pinned = guest.firmwareMembers.first(where: { $0.name == entry.name }) else { continue }
            guard seen.insert(entry.name).inserted else {
                throw FirmwareError.failed("duplicate member \(entry.name)")
            }
            guard entry.compressedSize == pinned.size, entry.method == 0 || entry.method == 8 else {
                throw FirmwareError.failed("\(entry.name) is not as expected")
            }
            plan.append(MemberPlan(name: entry.name, method: entry.method, crc: entry.crc,
                                   size: entry.size, compressedSize: entry.compressedSize,
                                   dataOffset: 0))
        }
        guard plan.count == guest.firmwareMembers.count else {
            throw FirmwareError.failed("the archive lacks members DoubleApple needs")
        }
        // The smallest first: what goes wrong with the archive shows in seconds.
        plan.sort { $0.compressedSize < $1.compressedSize }
        for i in plan.indices {
            let header = try await rangeGet(entryHeaderOffset(cd, entries, plan[i].name), 30)
            plan[i].dataOffset = try Self.memberDataOffset(
                header, headerOffset: entryHeaderOffset(cd, entries, plan[i].name),
                compressedSize: plan[i].compressedSize, archiveSize: guest.ipswSize)
        }
        return plan
    }

    /// The local-header offset recorded for `name` in the parsed entries.
    private func entryHeaderOffset(_ cd: [UInt8], _ entries: [ZipEntry], _ name: String) -> Int64 {
        entries.first { $0.name == name }?.header ?? 0
    }

    private struct ZipEntry {
        var name: String
        var method: Int
        var crc: UInt32
        var size: Int64
        var compressedSize: Int64
        var header: Int64
    }

    private static func parseCentralDirectory(_ cd: [UInt8], archiveSize: Int64,
                                              wanted: Set<String>) throws -> [ZipEntry] {
        var out: [ZipEntry] = []
        var p = 0
        func u16(_ at: Int) -> Int { Int(cd[at]) | Int(cd[at + 1]) << 8 }
        func u32(_ at: Int) -> UInt32 {
            UInt32(cd[at]) | UInt32(cd[at + 1]) << 8 | UInt32(cd[at + 2]) << 16 | UInt32(cd[at + 3]) << 24
        }
        func u64(_ at: Int) -> UInt64 { UInt64(u32(at)) | UInt64(u32(at + 4)) << 32 }
        while p + 46 <= cd.count, u32(p) == 0x0201_4B50 {
            let method = u16(p + 10)
            let crc = u32(p + 16)
            var compressedSize = Int64(u32(p + 20))
            var size = Int64(u32(p + 24))
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            var header = Int64(u32(p + 42))
            let entryLen = 46 + nameLen + extraLen + commentLen
            guard entryLen <= cd.count - p else {
                throw FirmwareError.failed("truncated ZIP central directory entry")
            }
            let nameStart = p + 46
            let extraStart = nameStart + nameLen
            let extraEnd = extraStart + extraLen
            let name = String(decoding: cd[nameStart..<extraStart], as: UTF8.self)
            // The ZIP64 extra field holds, in this order, those of the three that did not fit.
            var e = extraStart
            while e < extraEnd {
                guard extraEnd - e >= 4 else { throw FirmwareError.failed("truncated ZIP extra field") }
                let id = u16(e), len = u16(e + 2)
                guard len <= extraEnd - (e + 4) else { throw FirmwareError.failed("truncated ZIP extra field") }
                if id == 1 {
                    var f = e + 4
                    let fieldEnd = f + len
                    if size == 0xFFFF_FFFF {
                        guard fieldEnd - f >= 8 else { throw FirmwareError.failed("truncated ZIP64 extra field") }
                        size = Int64(u64(f)); f += 8
                    }
                    if compressedSize == 0xFFFF_FFFF {
                        guard fieldEnd - f >= 8 else { throw FirmwareError.failed("truncated ZIP64 extra field") }
                        compressedSize = Int64(u64(f)); f += 8
                    }
                    if header == 0xFFFF_FFFF {
                        guard fieldEnd - f >= 8 else { throw FirmwareError.failed("truncated ZIP64 extra field") }
                        header = Int64(u64(f))
                    }
                }
                e += 4 + len
            }
            if wanted.contains(name) {
                guard size >= 0, compressedSize >= 0, header >= 0, archiveSize >= 30,
                      header <= archiveSize - 30 else {
                    throw FirmwareError.failed("invalid ZIP64 bounds for \(name)")
                }
                out.append(ZipEntry(name: name, method: method, crc: crc, size: size,
                                    compressedSize: compressedSize, header: header))
            }
            p += entryLen
        }
        return out
    }

    private static func memberDataOffset(_ header: [UInt8], headerOffset: Int64,
                                         compressedSize: Int64, archiveSize: Int64) throws -> Int64 {
        guard header.count >= 30, le32(header, 0) == 0x0403_4B50 else {
            throw FirmwareError.failed("bad local header")
        }
        let nameLen = Int64(header[26]) | Int64(header[27]) << 8
        let extraLen = Int64(header[28]) | Int64(header[29]) << 8
        let localLen = 30 + nameLen + extraLen
        guard headerOffset >= 0, compressedSize >= 0, headerOffset <= archiveSize,
              localLen <= archiveSize - headerOffset else {
            throw FirmwareError.failed("local header outside archive")
        }
        let data = headerOffset + localLen
        guard compressedSize <= archiveSize - data else {
            throw FirmwareError.failed("member data outside archive")
        }
        return data
    }

    private static func findEOCD(_ tail: [UInt8]) -> Int? {
        guard tail.count >= 22 else { return nil }
        var i = tail.count - 22
        while i >= 0 {
            if le32(tail, i) == 0x0605_4B50 {
                let commentLen = Int(tail[i + 20]) | Int(tail[i + 21]) << 8
                if i + 22 + commentLen == tail.count { return i }
            }
            i -= 1
        }
        return nil
    }

    private static func le32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }
    private static func le64(_ b: [UInt8], _ at: Int) -> UInt64 {
        UInt64(le32(b, at)) | UInt64(le32(b, at + 4)) << 32
    }

    // MARK: - Fetching one member

    private func fetch(_ m: MemberPlan) async throws {
        if m.method == 8 && m.size > Self.maxDeflatedSize {
            throw FirmwareError.failed("deflated member of \(m.size) bytes")
        }
        let fm = FileManager.default
        let whole = fileURL(m.name)
        if fm.fileExists(atPath: whole.path) { return }
        let part = partURL(m.name)
        let list = chunksURL(m.name)
        let size = m.compressedSize
        var got = Self.chunksGot(part: part, list: list, size: size)
        if got.reduce(0, +) == 0 {
            try? fm.removeItem(at: part)
            try? fm.removeItem(at: list)
            fm.createFile(atPath: part.path, contents: nil)
            fm.createFile(atPath: list.path, contents: nil)
            got = Self.chunksGot(part: part, list: list, size: size)
        }
        // Make the part the member's whole size, with the list saying what of it is there.
        if let attrs = try? fm.attributesOfItem(atPath: part.path),
           (attrs[.size] as? NSNumber)?.int64Value != size {
            let handle = try FileHandle(forWritingTo: part)
            try handle.truncate(atOffset: UInt64(size))
            try handle.close()
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        let session = URLSession(configuration: .default)
        for i in 0..<got.count {
            if cancelled || Task.isCancelled { return }
            let want = Self.chunkSize(size: size, i: i)
            if got[i] >= want { continue }
            let from = Int64(i) * Self.chunkSize
            let start = from + got[i]
            let end = from + want - 1
            var request = URLRequest(url: guest.firmwareURL, timeoutInterval: 60)
            request.setValue("bytes=\(m.dataOffset + start)-\(m.dataOffset + end)", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw FirmwareError.failed("\(m.name): no answer from Apple's server")
            }
            // A 200 answer means the server ignored the range (or the archive
            // changed under us): never write a whole-archive answer at a
            // member offset.
            guard http.statusCode == 206 else {
                throw FirmwareError.failed("\(m.name): Apple's server did not answer the range request (HTTP \(http.statusCode))")
            }
            guard Int64(data.count) == want - got[i] else {
                throw FirmwareError.shortRead(m.name)
            }
            try handle.seek(toFileOffset: UInt64(start))
            try handle.write(contentsOf: data)
            got[i] = want
            recordChunk(i: i, got: got[i], want: want, list: list)
            await MainActor.run { self.doneBytes += Int64(data.count) }
        }
        try handle.close()

        if m.method == 8 {
            let inflated = inflatedURL(m.name)
            try? fm.removeItem(at: inflated)
            let crc = try inflate(part: part, to: inflated, expectedSize: m.size)
            guard crc == m.crc else {
                try? fm.removeItem(at: inflated)
                try? fm.removeItem(at: part)
                try? fm.removeItem(at: list)
                await MainActor.run { self.doneBytes = Self.bytesOnDisk(guest: self.guest, documents: self.documents) }
                throw FirmwareError.failed("\(m.name): wrong checksum")
            }
            if fm.fileExists(atPath: whole.path) { try fm.removeItem(at: whole) }
            try fm.moveItem(at: inflated, to: whole)
            try? fm.removeItem(at: part)
            try? fm.removeItem(at: list)
        } else {
            if m.crc != Self.noCRC {
                let crc = try crc32(of: part)
                guard crc == m.crc else {
                    try? fm.removeItem(at: part)
                    try? fm.removeItem(at: list)
                    await MainActor.run { self.doneBytes = Self.bytesOnDisk(guest: self.guest, documents: self.documents) }
                    throw FirmwareError.failed("\(m.name): wrong checksum")
                }
            }
            if fm.fileExists(atPath: whole.path) { try fm.removeItem(at: whole) }
            try fm.moveItem(at: part, to: whole)
            try? fm.removeItem(at: list)
        }
    }

    private func recordChunk(i: Int, got: Int64, want: Int64, list: URL) {
        let line = got >= want ? "\(i)\n" : "\(i)+\(got)\n"
        guard let handle = try? FileHandle(forWritingTo: list) else { return }
        defer { try? handle.close() }
        try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    // MARK: - HTTP ranges

    /// Bytes `from`..`from + count - 1` of the firmware archive.
    private func rangeGet(_ from: Int64, _ count: Int) async throws -> [UInt8] {
        guard from >= 0, count > 0, from <= guest.ipswSize - Int64(count) else {
            throw FirmwareError.failed("bad archive range")
        }
        var request = URLRequest(url: guest.firmwareURL, timeoutInterval: 60)
        request.setValue("bytes=\(from)-\(from + Int64(count) - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              data.count == count else {
            throw FirmwareError.failed("Apple's server did not answer the range request")
        }
        return [UInt8](data)
    }

    // MARK: - CRC and inflate

    private func crc32(of file: URL) throws -> UInt32 {
        var crc = CRC32()
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while true {
            if cancelled || Task.isCancelled { throw CancellationError() }
            let chunk = try handle.read(upToCount: 4 << 20) ?? Data()
            if chunk.isEmpty { break }
            crc.update(chunk)
        }
        return crc.value
    }

    /// Inflates a raw-deflate member to `dst`, returning its CRC; the inflated
    /// size must be exactly `expectedSize`.
    private func inflate(part: URL, to dst: URL, expectedSize: Int64) throws -> UInt32 {
        guard let src = try? FileHandle(forReadingFrom: part),
              let out = try? FileHandle(forWritingTo: dst) else {
            throw FirmwareError.failed("cannot open member for inflation")
        }
        defer { try? src.close(); try? out.close() }
        var crc = CRC32()
        var total: Int64 = 0
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, zlibVersion(), MemoryLayout<z_stream>.size) == Z_OK else {
            throw FirmwareError.failed("cannot start inflation")
        }
        defer { inflateEnd(&stream) }
        var inBuf = [UInt8](repeating: 0, count: 1 << 20)
        var outBuf = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            if cancelled || Task.isCancelled { throw CancellationError() }
            if stream.avail_in == 0 {
                let chunk = try src.read(upToCount: inBuf.count) ?? Data()
                if chunk.isEmpty { break }
                chunk.copyBytes(to: &inBuf, count: chunk.count)
                stream.next_in = UnsafeMutablePointer<UInt8>(mutating: inBuf)
                stream.avail_in = uInt(chunk.count)
            }
            stream.next_out = UnsafeMutablePointer<UInt8>(mutating: outBuf)
            stream.avail_out = uInt(outBuf.count)
            let beforeIn = stream.avail_in
            let rc = inflate(&stream, Z_NO_FLUSH)
            let produced = outBuf.count - Int(stream.avail_out)
            if produced > 0 {
                total += Int64(produced)
                guard total <= expectedSize else {
                    throw FirmwareError.failed("deflated member larger than expected")
                }
                let data = Data(bytes: outBuf, count: produced)
                crc.update(data)
                try out.write(contentsOf: data)
            }
            if rc == Z_STREAM_END { break }
            guard rc == Z_OK, produced > 0 || stream.avail_in != beforeIn else {
                throw FirmwareError.failed("bad deflated member")
            }
        }
        guard total == expectedSize else {
            throw FirmwareError.failed("short deflated member")
        }
        return crc.value
    }

    /// Deletes every downloaded member and partial (FirmwareDownload.delete).
    func deleteAll() {
        let fm = FileManager.default
        for member in guest.firmwareMembers {
            try? fm.removeItem(at: fileURL(member.name))
            try? fm.removeItem(at: partURL(member.name))
            try? fm.removeItem(at: chunksURL(member.name))
            try? fm.removeItem(at: inflatedURL(member.name))
        }
        doneBytes = 0
        errorMessage = nil
    }
}

/// CRC-32 as the zip archive records it (IEEE, reflected).
private struct CRC32 {
    private var state: UInt32 = 0xFFFF_FFFF
    var value: UInt32 { state ^ 0xFFFF_FFFF }

    mutating func update(_ data: Data) {
        var crc = state
        data.withUnsafeBytes { raw in
            var p = raw.bindMemory(to: UInt8.self).baseAddress!
            var remaining = raw.count
            while remaining > 0 {
                crc ^= UInt32(p.pointee)
                for _ in 0..<8 {
                    crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1)))
                }
                p = p.advanced(by: 1)
                remaining -= 1
            }
        }
        state = crc
    }
}

private enum FirmwareError: LocalizedError {
    case failed(String)
    case shortRead(String)

    var errorDescription: String? {
        switch self {
        case .failed(let why): return why
        case .shortRead(let m): return "The download for \(m) came up short; it will resume."
        }
    }
}
