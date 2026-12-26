// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Downloads one guest's firmware members from Apple's servers, resuming where a
/// stopped download left off. Mirrors the Android panel's FirmwareDownload:
/// the IPSW (or the Apple TV OTA) is fetched member by member with HTTP range
/// requests in 32 MiB chunks, each chunk recorded in a `.part.chunks` sidecar so
/// an interrupted download loses at most the chunks under way, and a member is
/// only accepted whole once its recorded size matches.
///
/// Downloads run in the foreground with URLSession (a background session cannot
/// be resumed across the app being suspended the way Android's service can;
/// BGTaskScheduler covers reinstalls later — see docs/ios-host-port.md).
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

    // MARK: - On-disk accounting

    /// How many bytes of each chunk of a member's `.part` are on storage.
    private static func chunksGot(part: URL, list: URL, size: Int64) -> [Int64] {
        let fm = FileManager.default
        let count = Int((size + chunkSize - 1) / chunkSize)
        var got = [Int64](repeating: 0, count: count)
        guard let have = (try? fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value,
              have <= size else { return got }
        guard let text = try? String(contentsOf: list, encoding: .ascii) else {
            // A `.part` without a list is one written from its start, as far as its length.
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
            got[i] = max(got[i], min(n, max(0, have - Int64(i) * chunkSize)))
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
        for member in guest.firmwareMembers {
            if cancelled || Task.isCancelled { return }
            try await downloadMember(member.name, size: member.size)
        }
    }

    private func downloadMember(_ member: String, size: Int64) async throws {
        let fm = FileManager.default
        let dest = fileURL(member)
        if fm.fileExists(atPath: dest.path) { return }  // whole already

        let part = partURL(member)
        let list = chunksURL(member)
        if !fm.fileExists(atPath: part.path) {
            fm.createFile(atPath: part.path, contents: nil)
            fm.createFile(atPath: list.path, contents: nil)
        }
        var got = Self.chunksGot(part: part, list: list, size: size)
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config)

        for i in 0..<got.count {
            if cancelled || Task.isCancelled { return }
            let want = Self.chunkSize(size: size, i: i)
            if got[i] >= want { continue }
            let start = Int64(i) * Self.chunkSize + got[i]
            let end = Int64(i) * Self.chunkSize + want - 1
            var request = URLRequest(url: guest.firmwareURL, timeoutInterval: 30)
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                throw FirmwareError.badResponse(member)
            }
            // A server may answer a range request with the whole member; only
            // the requested slice is ours to write.
            let slice: Data
            if http.statusCode == 206 {
                slice = data
            } else {
                let off = Int(start)
                guard data.count >= off + Int(want - got[i]) else {
                    throw FirmwareError.shortRead(member)
                }
                slice = data.subdata(in: off..<(off + Int(want - got[i])))
            }
            guard !slice.isEmpty else { throw FirmwareError.shortRead(member) }
            try handle.seek(toFileOffset: UInt64(start))
            try handle.write(contentsOf: slice)
            got[i] += Int64(slice.count)
            recordChunk(i: i, got: got[i], want: want, list: list)
            await MainActor.run { self.doneBytes += Int64(slice.count) }
        }
        try handle.close()
        // Whole and checked: promote `.part` to the member's own name.
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: part, to: dest)
        try? fm.removeItem(at: list)
    }

    private func recordChunk(i: Int, got: Int64, want: Int64, list: URL) {
        let line = got >= want ? "\(i)\n" : "\(i)+\(got)\n"
        guard let handle = try? FileHandle(forWritingTo: list) else { return }
        defer { try? handle.close() }
        try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    /// Deletes every downloaded member and partial (FirmwareDownload.delete).
    func deleteAll() {
        let fm = FileManager.default
        for member in guest.firmwareMembers {
            try? fm.removeItem(at: fileURL(member.name))
            try? fm.removeItem(at: partURL(member.name))
            try? fm.removeItem(at: chunksURL(member.name))
        }
        doneBytes = 0
        errorMessage = nil
    }
}

private enum FirmwareError: LocalizedError {
    case badResponse(String)
    case shortRead(String)

    var errorDescription: String? {
        switch self {
        case .badResponse(let m): return "Apple's server did not answer the download for \(m)."
        case .shortRead(let m): return "The download for \(m) came up short; it will resume."
        }
    }
}
