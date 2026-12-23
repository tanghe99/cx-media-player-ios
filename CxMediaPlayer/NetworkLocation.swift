import Foundation
import UIKit

/// 其他网盘（SMB / FTP）位置的持久化模型
struct NetworkLocation: Codable {
    enum Kind: String, Codable {
        case smb
        case ftp
    }

    var id: String
    var name: String
    var kind: Kind
    var host: String
    var port: String
    var username: String
    var password: String
    /// SMB 共享名；FTP 为初始目录
    var share: String

    var scheme: String { kind == .smb ? "smb" : "ftp" }

    var detail: String {
        var text = "\(scheme)://\(host)"
        if !port.isEmpty { text += ":\(port)" }
        if !share.isEmpty { text += "/" + share }
        if !username.isEmpty { text += " · \(username)" }
        return text
    }

    var symbolName: String {
        kind == .smb ? "server.rack" : "arrow.up.arrow.down.circle"
    }
}

final class NetworkLocationStore {
    static let shared = NetworkLocationStore()
    private let storageKey = "network_locations_v1"
    private(set) var locations: [NetworkLocation] = []

    private init() { load() }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([NetworkLocation].self, from: data) else { return }
        locations = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(locations) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func addOrUpdate(_ location: NetworkLocation) {
        if let index = locations.firstIndex(where: { $0.id == location.id }) {
            locations[index] = location
        } else {
            locations.append(location)
        }
        persist()
    }

    func remove(id: String) {
        locations.removeAll { $0.id == id }
        persist()
    }
}

/// SMB / FTP 目录里的一个条目，与具体的协议实现解耦
struct RemoteEntry {
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
    let url: URL
}

enum RemoteEntrySupport {
    /// 统一的缓存目录：SMB / FTP 的图片下载后放在这里供播放器与缩略图复用
    static func cacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("NetworkLocationCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func localCacheURL(for url: URL) -> URL {
        let key = url.absoluteString
        let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        return cacheDirectory().appendingPathComponent("\(stableKey(key))\(ext)")
    }

    /// 按 URL 反查所属网盘位置，并还原出相对共享/初始目录的路径
    static func resolve(url: URL) -> (NetworkLocation, String)? {
        guard let scheme = url.scheme?.lowercased(), scheme == "smb" || scheme == "ftp",
              let host = url.host else { return nil }
        let candidates = NetworkLocationStore.shared.locations.filter {
            $0.scheme == scheme && $0.host == host
        }
        let rawPath = (url.path.removingPercentEncoding ?? url.path)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let location = candidates.first(where: { item in
            let share = item.share.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return share.isEmpty || rawPath == share || rawPath.hasPrefix(share + "/")
        }) ?? candidates.first
        guard let location = location else { return nil }
        var relative = rawPath
        let share = location.share.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !share.isEmpty && relative.hasPrefix(share) {
            relative = String(relative.dropFirst(share.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return (location, relative)
    }

    /// 同步取回 smb:// / ftp:// 图片数据（已下载过则直接读缓存）
    /// 供缩略图与播放页在后台队列调用，避免把非 HTTP 地址误交给 URLSession
    static func loadData(from url: URL) -> Data? {
        let cached = localCacheURL(for: url)
        if let data = try? Data(contentsOf: cached), !data.isEmpty { return data }
        guard let (location, path) = resolve(url: url) else { return nil }
        let semaphore = DispatchSemaphore(value: 0)
        let finish: (Error?) -> Void = { _ in semaphore.signal() }
        if location.kind == .smb, let client = SMBClient(location: location) {
            client.download(path: path, to: cached, completion: finish)
        } else if location.kind == .ftp {
            FTPClient(location: location).download(path: path, to: cached, completion: finish)
        } else { return nil }
        _ = semaphore.wait(timeout: .now() + 60)
        return try? Data(contentsOf: cached)
    }

    private static func stableKey(_ text: String) -> String {
        // 不引入 CryptoKit，简单地把非字母数字折叠成一个稳定的短名
        var out = ""
        var hash: UInt64 = 5381
        for scalar in text.unicodeScalars {
            hash = (hash &* 33) &+ UInt64(scalar.value)
            let text = String(scalar)
            if text.count == 1, let ch = text.first, ch.isLetter || ch.isNumber {
                out.append(ch)
                if out.count >= 24 { break }
            }
        }
        return out + "-" + String(hash, radix: 16)
    }
}
