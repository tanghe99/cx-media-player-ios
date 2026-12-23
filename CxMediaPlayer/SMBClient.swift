import Foundation
import AMSMB2

/// SMB2/3 共享访问封装：列目录、列共享、下载文件到缓存。
/// 媒体播放不走这里，而是把 smb:// 直连地址交给 libVLC 边下边播。
final class SMBClient {
    let location: NetworkLocation
    private let manager: SMB2Manager
    private var connected = false

    init?(location: NetworkLocation) {
        guard !location.host.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "smb"
        comps.host = location.host
        if !location.port.isEmpty, let port = Int(location.port) { comps.port = port }
        guard let url = comps.url else { return nil }
        let credential: URLCredential?
        if location.username.isEmpty {
            credential = nil
        } else {
            credential = URLCredential(user: location.username,
                                        password: location.password,
                                        persistence: .none)
        }
        guard let manager = SMB2Manager(url: url, domain: "", credential: credential) else { return nil }
        self.location = location
        self.manager = manager
    }

    var shareName: String { location.share }

    /// 生成 libVLC 可以直接打开的 smb:// 地址（含账号密码）
    func remoteURL(path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "smb"
        comps.host = location.host
        if !location.port.isEmpty { comps.port = Int(location.port) }
        if !location.username.isEmpty {
            comps.user = location.username
            comps.password = location.password
        }
        var full = ""
        if !location.share.isEmpty { full += "/" + location.share }
        if !path.isEmpty {
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !clean.isEmpty { full += "/" + clean }
        }
        comps.path = full.isEmpty ? "/" : full
        return comps.url
    }

    private func connect(_ completion: @escaping (Error?) -> Void) {
        if connected { completion(nil); return }
        guard !location.share.isEmpty else {
            completion(NSError(domain: "SMBClient", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "未设置共享名，请编辑该网盘位置"]))
            return
        }
        manager.connectShare(name: location.share) { error in
            if error == nil { self.connected = true }
            completion(error)
        }
    }

    func listShares(completion: @escaping (Result<[String], Error>) -> Void) {
        manager.listShares { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let shares): completion(.success(shares.map { $0.name }))
                case .failure(let error): completion(.failure(error))
                }
            }
        }
    }

    func listDirectory(path: String, completion: @escaping (Result<[RemoteEntry], Error>) -> Void) {
        connect { error in
            if let error = error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            self.manager.contentsOfDirectory(atPath: clean) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let attributes):
                        var entries: [RemoteEntry] = []
                        for dict in attributes {
                            guard let name = dict[.nameKey] as? String,
                                  name != ".", name != ".." else { continue }
                            let isDir = (dict[.isDirectoryKey] as? NSNumber)?.boolValue ?? false
                            let size = (dict[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
                            let modified = dict[.contentModificationDateKey] as? Date
                            let childPath = clean.isEmpty ? name : clean + "/" + name
                            guard let url = self.remoteURL(path: childPath) else { continue }
                            entries.append(RemoteEntry(name: name, isDirectory: isDir,
                                                      size: size, modified: modified, url: url))
                        }
                        completion(.success(entries))
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    func download(path: String, to localURL: URL, completion: @escaping (Error?) -> Void) {
        connect { error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            self.manager.downloadItem(atPath: clean, to: localURL, progress: nil) { error in
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    func disconnect() {
        connected = false
        manager.disconnectShare()
    }
}
