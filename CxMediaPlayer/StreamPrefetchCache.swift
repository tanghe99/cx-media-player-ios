import Foundation

/// 下一条视频的「首段字节」预缓冲。
///
/// 4K 原片常达数 GB，这里只保存文件头部若干 MB（EBML / moov 与前几帧）
/// 与尾部少量字节（非 faststart 的 MP4 把 moov 放在文件末尾），按远端 offset
/// 稀疏写入 Caches/StreamPrefetch，索引记录已覆盖区间。播放路径按 Range 查命中，
/// 命中即本地回填、零网络 RTT；未命中照旧走网络，绝不整段下载缓存。
final class StreamPrefetchCache {

    static let shared = StreamPrefetchCache()

    struct Snapshot {
        let totalLength: Int64
        let contentType: String?
        /// 已覆盖的 [start, end)，升序、已合并、互不重叠
        let covered: [(Int64, Int64)]

        func contains(offset: Int64, length: Int64) -> Bool {
            guard length > 0, offset >= 0 else { return false }
            let end = offset + length
            var cursor = offset
            for (start, stop) in covered {
                if stop <= cursor { continue }
                if start > cursor { return false }
                cursor = max(cursor, stop)
                if cursor >= end { return true }
            }
            return false
        }
    }

    private final class Entry {
        var totalLength: Int64 = 0
        var contentType: String?
        var covered: [(Int64, Int64)] = []
        var updatedAt = Date()
        let fileURL: URL

        init(fileURL: URL) { self.fileURL = fileURL }

        func snapshot() -> Snapshot {
            return Snapshot(totalLength: totalLength, contentType: contentType, covered: covered)
        }

        func add(_ range: (Int64, Int64)) {
            var merged = covered + [range]
            merged.sort { $0.0 < $1.0 }
            var result: [(Int64, Int64)] = []
            for item in merged {
                if var last = result.last, item.0 <= last.1 {
                    last.1 = max(last.1, item.1)
                    result[result.count - 1] = last
                } else {
                    result.append(item)
                }
            }
            covered = result
        }

        var byteCount: Int64 {
            covered.reduce(Int64(0)) { $0 + ($1.1 - $1.0) }
        }
    }

    private let lock = NSLock()
    private let io = DispatchQueue(label: "com.alphainventor.cxmediaplayer.prefetchio")
    private var entries: [String: Entry] = [:]
    private let directory: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("StreamPrefetch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directory = dir
    }

    /// 同一 URL 在不同 WebDAV 账户下内容可能不同，把鉴权头一起纳入 key
    static func key(remoteURL: URL, headers: [String: String]) -> String {
        let auth = headers["Authorization"] ?? ""
        return fnv1a(remoteURL.absoluteString + "|" + auth)
    }

    private static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in Array(text.utf8) {
            hash ^= UInt64(byte)
            hash = hash &* 16777619
        }
        return String(format: "%016llx", hash)
    }

    func snapshot(_ key: String) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.snapshot()
    }

    /// 预取任务拿到响应头时登记文件总长与 MIME，并准备稀疏文件
    func begin(key: String, totalLength: Int64, contentType: String?) {
        lock.lock()
        let entry: Entry
        if let existing = entries[key] {
            entry = existing
        } else {
            let url = directory.appendingPathComponent(key + ".bin")
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            entry = Entry(fileURL: url)
            entries[key] = entry
        }
        if totalLength > 0 { entry.totalLength = totalLength }
        if let contentType = contentType { entry.contentType = contentType }
        entry.updatedAt = Date()
        lock.unlock()
    }

    /// 按远端 offset 稀疏落盘；索引合并到已覆盖区间
    func write(key: String, offset: Int64, data: Data) {
        guard !data.isEmpty, offset >= 0 else { return }
        lock.lock()
        guard let entry = entries[key] else { lock.unlock(); return }
        let url = entry.fileURL
        entry.updatedAt = Date()
        lock.unlock()
        io.async {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            try? handle.seek(toOffset: UInt64(offset))
            try? handle.write(contentsOf: data)
            self.lock.lock()
            if let current = self.entries[key] {
                current.add((offset, offset + Int64(data.count)))
            }
            self.lock.unlock()
        }
    }

    /// 仅当 [offset, offset+length) 被完整覆盖时返回数据，否则 nil（交给网络路径）
    func read(key: String, offset: Int64, length: Int64) -> Data? {
        guard length > 0, offset >= 0 else { return nil }
        lock.lock()
        guard let entry = entries[key] else { lock.unlock(); return nil }
        let snap = entry.snapshot()
        let url = entry.fileURL
        entry.updatedAt = Date()
        lock.unlock()
        guard snap.contains(offset: offset, length: length) else { return nil }
        let result: Data? = io.sync {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            try? handle.seek(toOffset: UInt64(offset))
            return try? handle.read(upToCount: Int(length))
        }
        guard let data = result, Int64(data.count) == length else { return nil }
        return data
    }

    func invalidate(_ key: String) {
        lock.lock()
        let url = entries.removeValue(forKey: key)?.fileURL
        lock.unlock()
        if let url = url {
            io.async { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// 按 LRU 控制磁盘占用，最多保留 4 条素材的预缓冲
    func trim() {
        lock.lock()
        let limit = DeviceProfile.prefetchCacheLimit
        let ordered = entries.sorted { $0.value.updatedAt < $1.value.updatedAt }
        var total: Int64 = ordered.reduce(Int64(0)) { $0 + $1.value.byteCount }
        var removed: [URL] = []
        for (key, entry) in ordered {
            guard total > limit || entries.count - removed.count > 4 else { break }
            total -= entry.byteCount
            entries.removeValue(forKey: key)
            removed.append(entry.fileURL)
        }
        lock.unlock()
        if !removed.isEmpty {
            io.async { removed.forEach { try? FileManager.default.removeItem(at: $0) } }
        }
    }
}
