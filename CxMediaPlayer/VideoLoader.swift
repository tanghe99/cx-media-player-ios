import Foundation

enum VideoLoadResult {
    case success(URL)
    case failure(String)
}

/// 远程视频加载器。
/// AVPlayer 播放 WebDAV 远程视频时无法可靠携带 Basic 鉴权头，也常因自签名 HTTPS、
/// Range 响应不完整等原因一直黑屏；这里改用与 WebDAV 相同的会话把视频完整下载到本地缓存，
/// 再由 AVPlayer 播放本地文件，并回调下载进度。
final class VideoLoader {
    static let shared = VideoLoader()

    private let queue = DispatchQueue(label: "com.alphainventor.cxmediaplayer.videoloader")
    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private var running: [String: VideoDownloadTask] = [:]

    private init() {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        cacheDirectory = base.appendingPathComponent("VideoCache", isDirectory: true)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    /// 加载视频。本地文件直接返回；远程文件先查缓存，没有则下载。
    /// progress / completion 均在主线程回调。
    func load(item: MediaItem,
              progress: @escaping (Double) -> Void,
              completion: @escaping (VideoLoadResult) -> Void) {
        if let local = item.localURL {
            DispatchQueue.main.async { completion(.success(local)) }
            return
        }
        guard let remote = item.remoteURL else {
            DispatchQueue.main.async { completion(.failure("无效的视频地址")) }
            return
        }
        let destination = cacheFileURL(for: remote, name: item.name)
        queue.async {
            if self.isValidCache(destination, expectedSize: item.size) {
                DispatchQueue.main.async { completion(.success(destination)) }
                return
            }
            try? self.fileManager.removeItem(at: destination)
            self.running[destination.path]?.cancel()
            let task = VideoDownloadTask(
                url: remote,
                headers: item.headers,
                destination: destination,
                progress: { value in
                    DispatchQueue.main.async { progress(value) }
                },
                completion: { [weak self] result in
                    DispatchQueue.main.async {
                        self?.queue.async { self?.running.removeValue(forKey: destination.path) }
                        completion(result)
                        if case .success = result {
                            self?.trimCache(keeping: destination)
                        }
                    }
                }
            )
            self.running[destination.path] = task
        }
    }

    private func cacheFileURL(for url: URL, name: String) -> URL {
        // 使用 FNV-1a 生成稳定哈希，避免 String.hashValue 每次启动变化导致缓存失效
        var hash: UInt64 = 1469598103934665603
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        let ext = (name as NSString).pathExtension.lowercased()
        let safeExt = ext.isEmpty || ext.count > 8 ? "mp4" : ext
        return cacheDirectory.appendingPathComponent(String(hash, radix: 16) + "." + safeExt)
    }

    private func isValidCache(_ url: URL, expectedSize: Int64) -> Bool {
        guard fileManager.fileExists(atPath: url.path),
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int64 else {
            return false
        }
        if size <= 0 { return false }
        if expectedSize > 0 && size != expectedSize { return false }
        return true
    }

    /// 缓存上限 1.5GB，超出时按最近使用时间淘汰旧文件
    private func trimCache(keeping: URL?) {
        queue.async {
            let limit: Int64 = 1_500_000_000
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            guard let urls = try? self.fileManager.contentsOfDirectory(
                at: self.cacheDirectory,
                includingPropertiesForKeys: keys,
                options: []) else {
                return
            }
            var entries: [(URL, Int64, Date)] = []
            var total: Int64 = 0
            for url in urls {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let size = Int64(values?.fileSize ?? 0)
                let date = values?.contentModificationDate ?? Date.distantPast
                entries.append((url, size, date))
                total += size
            }
            guard total > limit else { return }
            entries.sort { $0.2 < $1.2 }
            for entry in entries {
                if total <= limit { break }
                if entry.0 == keeping { continue }
                try? self.fileManager.removeItem(at: entry.0)
                total -= entry.1
            }
        }
    }
}

private final class VideoDownloadTask: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let progress: (Double) -> Void
    private let completion: (VideoLoadResult) -> Void
    private var session: URLSession?
    private var finished = false
    private var lastReportedPercent = -1

    init(url: URL,
         headers: [String: String],
         destination: URL,
         progress: @escaping (Double) -> Void,
         completion: @escaping (VideoLoadResult) -> Void) {
        self.destination = destination
        self.progress = progress
        self.completion = completion
        super.init()
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let task = session.downloadTask(with: request)
        task.resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        let percent = Int(ratio * 100)
        guard percent != lastReportedPercent else { return }
        lastReportedPercent = percent
        progress(ratio)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !finished else { return }
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode >= 400 {
            finished = true
            let message: String
            if http.statusCode == 401 || http.statusCode == 403 {
                message = "WebDAV 认证失败（HTTP \(http.statusCode)）"
            } else {
                message = "服务器返回 HTTP \(http.statusCode)"
            }
            completion(.failure(message))
            return
        }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: location, to: destination)
            finished = true
            completion(.success(destination))
        } catch {
            finished = true
            completion(.failure("保存视频失败：\(error.localizedDescription)"))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        guard let error = error, !finished else { return }
        let code = (error as NSError).code
        if code == NSURLErrorCancelled { return }
        finished = true
        let message: String
        switch code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            message = "无法连接服务器：\(error.localizedDescription)"
        case NSURLErrorTimedOut:
            message = "下载超时，请检查网络后重试"
        default:
            message = error.localizedDescription
        }
        completion(.failure(message))
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
