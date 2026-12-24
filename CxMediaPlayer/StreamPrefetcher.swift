import Foundation

/// 在当前视频稳定播放时，低优先级预取下一条视频的头部 / 尾部字节。
///
/// 与播放用的 ProxySession 隔离：单连接、串行、networkServiceType = .background，
/// 且只在当前素材已出帧并延时后启动，避免与正在播放的 4K 拉流抢带宽。
final class StreamPrefetcher: NSObject, URLSessionDataDelegate {

    static let shared = StreamPrefetcher()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 1
        // 优先级低于播放链路的 .video，系统调度会先保证当前播放
        config.networkServiceType = .background
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }()

    private final class Job {
        let key: String
        let offset: Int64
        let limit: Int64
        let isTail: Bool
        var received: Int64 = 0
        var totalLength: Int64 = 0

        init(key: String, offset: Int64, limit: Int64, isTail: Bool) {
            self.key = key
            self.offset = offset
            self.limit = limit
            self.isTail = isTail
        }
    }

    private let lock = NSLock()
    private var active: [Int: Job] = [:]
    private var tasks: [Int: URLSessionDataTask] = [:]
    private var currentKey: String?
    private var currentURL: URL?
    private var currentHeaders: [String: String] = [:]

    /// 开始（或保持）某条视频的预缓冲。已完整预取过就直接返回。
    func prefetch(remoteURL: URL, headers: [String: String]) {
        let key = StreamPrefetchCache.key(remoteURL: remoteURL, headers: headers)
        lock.lock()
        let alreadyRunning = currentKey == key && !active.isEmpty
        lock.unlock()
        if alreadyRunning { return }

        let head = DeviceProfile.prefetchHeadBytes
        if let snap = StreamPrefetchCache.shared.snapshot(key), snap.totalLength > 0,
           snap.contains(offset: 0, length: min(head, snap.totalLength)) {
            return
        }

        cancelAll()
        lock.lock()
        currentKey = key
        currentURL = remoteURL
        currentHeaders = headers
        lock.unlock()
        startJob(offset: 0, limit: head, isTail: false)
    }

    /// 手指已确定滑向某个素材：把在途预取任务提优先级，但不取消、不重复发起
    func promote(key: String) {
        lock.lock()
        let all = currentKey == key ? Array(tasks.values) : []
        lock.unlock()
        all.forEach { $0.priority = 0.75 }
    }

    /// 切换素材或离开播放页时清掉带宽占用；except 传目标 key 可保留它的预取结果
    func cancelAll(except key: String? = nil) {
        lock.lock()
        if let except = key, currentKey == except {
            lock.unlock()
            return
        }
        let all = Array(tasks.values)
        tasks.removeAll()
        active.removeAll()
        currentKey = nil
        currentURL = nil
        currentHeaders = [:]
        lock.unlock()
        all.forEach { $0.cancel() }
    }

    private func startJob(offset: Int64, limit: Int64, isTail: Bool) {
        lock.lock()
        guard let key = currentKey, let url = currentURL else { lock.unlock(); return }
        let headers = currentHeaders
        lock.unlock()

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=\(offset)-\(offset + limit - 1)", forHTTPHeaderField: "Range")

        let task = session.dataTask(with: request)
        task.priority = isTail ? 0.5 : 0.25
        let job = Job(key: key, offset: offset, limit: limit, isTail: isTail)
        lock.lock()
        active[task.taskIdentifier] = job
        tasks[task.taskIdentifier] = task
        lock.unlock()
        task.resume()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            return
        }
        var total: Int64 = 0
        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            let text = contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            total = Int64(text) ?? 0
        }
        if total <= 0, http.statusCode == 200,
           let text = http.value(forHTTPHeaderField: "Content-Length") {
            total = Int64(text) ?? 0
        }
        let mime = http.value(forHTTPHeaderField: "Content-Type")

        lock.lock()
        if let job = active[dataTask.taskIdentifier] { job.totalLength = total }
        let jobKey = active[dataTask.taskIdentifier]?.key
        lock.unlock()
        if let jobKey = jobKey {
            StreamPrefetchCache.shared.begin(key: jobKey, totalLength: total, contentType: mime)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        guard let job = active[dataTask.taskIdentifier],
              job.received + Int64(data.count) <= job.limit else { lock.unlock(); return }
        let offset = job.offset + job.received
        job.received += Int64(data.count)
        let key = job.key
        lock.unlock()
        StreamPrefetchCache.shared.write(key: key, offset: offset, data: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = active.removeValue(forKey: task.taskIdentifier)
        tasks.removeValue(forKey: task.taskIdentifier)
        let key = currentKey
        lock.unlock()
        StreamPrefetchCache.shared.trim()

        guard let job = job, error == nil, !job.isTail, key == job.key else { return }
        // MP4 的 moov 可能在末尾：头部取完后再补一小段尾部，覆盖非 faststart 文件
        let tail = DeviceProfile.prefetchTailBytes
        let head = DeviceProfile.prefetchHeadBytes
        guard job.totalLength > head + tail else { return }
        let tailStart = job.totalLength - tail
        if let snap = StreamPrefetchCache.shared.snapshot(job.key),
           snap.contains(offset: tailStart, length: tail) { return }
        startJob(offset: tailStart, limit: tail, isTail: true)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        if method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest {
            lock.lock()
            let headers = currentHeaders
            lock.unlock()
            if let auth = headers["Authorization"], auth.lowercased().hasPrefix("basic "),
               let decoded = Data(base64Encoded: String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
               let text = String(data: decoded, encoding: .utf8),
               let colon = text.range(of: ":") {
                completionHandler(.useCredential,
                                   URLCredential(user: String(text[..<colon.lowerBound]),
                                                 password: String(text[colon.upperBound...]),
                                                 persistence: .none))
                return
            }
        }
        completionHandler(.performDefaultHandling, nil)
    }
}
