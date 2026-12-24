import Foundation
import Network

/// 本地 HTTP 代理：libVLC 只连接 127.0.0.1 回环地址，由本类把它的 Range 请求
/// 用已验证过自签证书 / Basic 鉴权的 URLSession 转发给 WebDAV 服务器。
/// 这样 4K 大文件保持边下边播，不再因为证书或鉴权失败退化成整段下载。
final class LocalStreamProxy {

    static let shared = LocalStreamProxy()

    private let queue = DispatchQueue(label: "com.alphainventor.cxmediaplayer.localproxy")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var targetURL: URL?
    private var targetHeaders: [String: String] = [:]
    private var handlers: [ObjectIdentifier: ProxyConnection] = [:]
    private var waiting: [(@Sendable (URL?) -> Void)] = []
    private var prefetchedURL: URL?

    /// 只做 DNS/TCP/TLS 预连接（首个 Range 探测），不切换代理目标、不断开当前播放的转发。
    /// 抖音式滑屏在手指确定方向时即可对下一个 4K 视频调用，缩短起播等待。
    func warmUp(remoteURL: URL, headers: [String: String]) {
        queue.async {
            ProxySession.shared.warmUp(remoteURL: remoteURL, headers: headers)
        }
    }

    /// 预连接下一条素材：握手预热 + 提前启动本地回环监听，但绝不改 targetURL、
    /// 也绝不关闭当前播放的转发连接，因此不会打断正在播放的视频。
    func prefetch(remoteURL: URL, headers: [String: String]) {
        queue.async {
            ProxySession.shared.warmUp(remoteURL: remoteURL, headers: headers)
            self.prefetchedURL = remoteURL
            if self.listener == nil { self.startListener() }
        }
    }

    /// 启动（或复用）代理并返回本地地址；回调在主线程
    func prepare(remoteURL: URL, headers: [String: String], completion: @escaping (URL?) -> Void) {
        queue.async {
            let alreadyWarmed = self.prefetchedURL == remoteURL
            self.prefetchedURL = nil
            self.targetURL = remoteURL
            self.targetHeaders = headers
            if !alreadyWarmed { ProxySession.shared.warmUp(remoteURL: remoteURL, headers: headers) }
            // 切换素材时终止上一路转发，避免旧请求占用带宽拖慢 4K 起播
            let stale = self.handlers.values
            self.handlers.removeAll()
            stale.forEach { $0.close() }
            if self.port > 0, self.listener != nil {
                let url = self.makeLocalURL()
                DispatchQueue.main.async { completion(url) }
                return
            }
            self.waiting.append(completion)
            if self.listener != nil { return }
            self.startListener()
        }
    }

    private func makeLocalURL() -> URL? {
        guard port > 0 else { return nil }
        // 代理内部由 targetURL 决定取哪个文件，本地 path 无需复刻远端文件名。
        // 用纯 ASCII 固定路径，避免中文/空格/特殊字符让 URL(string:) 返回 nil，
        // 进而静默退回 VLC 直连（自签证书会失败）→ 整段下载缓存，4K 就变得极慢。
        let raw = targetURL?.pathExtension.lowercased() ?? ""
        let ascii = raw.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = ascii && !raw.isEmpty ? raw : "webm"
        return URL(string: "http://127.0.0.1:\(port)/stream.\(ext)")
    }

    private func startListener() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: .any)
        guard let listener = try? NWListener(using: parameters) else {
            flushWaiting(nil)
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.port = listener.port?.rawValue ?? 0
                if self.port == 0 { self.flushWaiting(nil); return }
                let url = self.makeLocalURL()
                self.flushWaiting(url)
            case .failed, .cancelled:
                self.port = 0
                self.listener = nil
                self.flushWaiting(nil)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
    }

    private func flushWaiting(_ url: URL?) {
        let callbacks = waiting
        waiting.removeAll()
        DispatchQueue.main.async { callbacks.forEach { $0(url) } }
    }

    private func handle(_ connection: NWConnection) {
        guard let remote = targetURL else { connection.cancel(); return }
        let handler = ProxyConnection(connection: connection,
                                      remoteURL: remote,
                                      headers: targetHeaders)
        let key = ObjectIdentifier(handler)
        handlers[key] = handler
        handler.onClose = { [weak self] in
            self?.queue.async { self?.handlers.removeValue(forKey: key) }
        }
        connection.stateUpdateHandler = { [weak handler] state in
            switch state {
            case .ready: handler?.readRequest()
            case .failed, .cancelled: handler?.close()
            default: break
            }
        }
        connection.start(queue: queue)
    }
}

/// 全局共享的 URLSession：所有 Range 请求复用同一连接池。
/// 4K 拖动进度时 libVLC 会连续发起新 Range 请求，若每个请求都新建
/// URLSession 会反复 TCP/TLS 握手，seek 响应明显变慢。
private final class ProxySession: NSObject, URLSessionDataDelegate {

    static let shared = ProxySession()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = DeviceProfile.proxyMaxConnections
        // 标记为视频流，系统会优先调度这段网络传输，4K 高码率下抖动更小
        config.networkServiceType = .video
        // 并发 delegate 队列：4K 起播/seek 时会有多条 Range 转发，
        // 串行队列会让 didReceive data 互相排队，直接拖慢首帧
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(4, DeviceProfile.proxyMaxConnections / 2)
        queue.qualityOfService = .userInitiated
        return URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }()
    private let lock = NSLock()
    private var handlers: [Int: ProxyConnection] = [:]
    /// 预热任务没有 ProxyConnection，但要带上鉴权头才能完成 Basic / 自签证书握手
    private var warmUpHeaders: [Int: [String: String]] = [:]

    func dataTask(_ request: URLRequest, handler: ProxyConnection) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.lock()
        handlers[task.taskIdentifier] = handler
        lock.unlock()
        return task
    }

    func remove(_ task: URLSessionTask) {
        lock.lock()
        handlers.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
    }

    /// 连接预热：在 libVLC 真正来连之前先完成 WebDAV 的 TLS / Basic 握手，
    /// 并把一条可复用的连接放进共享连接池，减少首个 Range 请求的 RTT。
    /// 该任务没有 handler 映射，回调会被安全忽略。
    func warmUp(remoteURL: URL, headers: [String: String]) {
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 20
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request)
        lock.lock()
        warmUpHeaders[task.taskIdentifier] = headers
        lock.unlock()
        task.resume()
    }

    private func handler(for task: URLSessionTask) -> ProxyConnection? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let handler = handler(for: dataTask) else {
            // 预热任务没有转发目标：让它正常读完这 2 个字节再结束，
            // TLS/TCP 连接才会回到共享连接池，供下一条素材的首个 Range 复用
            completionHandler(.allow)
            return
        }
        handler.handle(response: response, completion: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(for: dataTask)?.handle(data: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let warm = warmUpHeaders.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let handler = handler(for: task) else {
            // 预热任务：握手已完成，连接池里留下可复用的连接
            _ = warm
            return
        }
        remove(task)
        handler.handleComplete()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let handler = handler(for: task) {
            handler.handle(challenge: challenge, completion: completionHandler)
            return
        }
        // 预热任务也要放行自签证书并带上 Basic 凭据，否则预热只会失败一次握手
        lock.lock()
        let headers = warmUpHeaders[task.taskIdentifier]
        lock.unlock()
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        if (method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest),
           let auth = headers?["Authorization"], auth.lowercased().hasPrefix("basic "),
           let decoded = Data(base64Encoded: String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
           let text = String(data: decoded, encoding: .utf8),
           let colon = text.range(of: ":") {
            completionHandler(.useCredential,
                               URLCredential(user: String(text[..<colon.lowerBound]),
                                             password: String(text[colon.upperBound...]),
                                             persistence: .none))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}

/// 一次 HTTP 请求 = 一个连接 = 一个带 Range 的转发任务
private final class ProxyConnection: NSObject {

    let connection: NWConnection
    private let remoteURL: URL
    private let headers: [String: String]
    var onClose: (() -> Void)?

    private var buffer = Data()
    private var task: URLSessionDataTask?
    private var headerSent = false
    private var headOnly = false
    private var closed = false
    private let lock = NSLock()
    /// 有限并发发送：既避免 4K 高码率下 NWConnection 缓冲无限堆积，
    /// 又不能串行到每次只发一块（那样会把转发限速成播放码率，起播明显变慢）
    private var pending = [Data]()
    private var inFlight = 0
    private let maxInFlight = DeviceProfile.proxyMaxInFlight

    init(connection: NWConnection, remoteURL: URL, headers: [String: String]) {
        self.connection = connection
        self.remoteURL = remoteURL
        self.headers = headers
        super.init()
    }

    func readRequest() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self = self else { return }
            if let data = data { self.buffer.append(data) }
            let separator = Data("\r\n\r\n".utf8)
            if let found = self.buffer.range(of: separator) {
                let headData = self.buffer.subdata(in: 0..<found.lowerBound)
                let head = String(data: headData, encoding: .utf8) ?? ""
                self.startTransfer(head: head)
            } else if complete || error != nil {
                self.close()
            } else {
                self.readRequest()
            }
        }
    }

    private func startTransfer(head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let first = lines.first ?? ""
        guard first.hasPrefix("GET ") || first.hasPrefix("HEAD ") else { close(); return }
        headOnly = first.hasPrefix("HEAD ")
        var range: String?
        for line in lines.dropFirst() {
            let lowered = line.lowercased()
            if lowered.hasPrefix("range:") {
                let value = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("bytes=") { range = String(value.dropFirst(6)) }
            }
        }
        // 上一条视频播放期间已预缓冲的字节：命中就本地构造 206 直接回给 libVLC
        if serveFromCache(range: range) { return }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 60
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let range = range { request.setValue("bytes=" + range, forHTTPHeaderField: "Range") }
        task = ProxySession.shared.dataTask(request, handler: self)
        task?.resume()
    }

    /// 只有整个 Range 落在预缓冲区间内才命中；未命中返回 false 走原转发路径
    private func serveFromCache(range: String?) -> Bool {
        let key = StreamPrefetchCache.key(remoteURL: remoteURL, headers: headers)
        guard let snap = StreamPrefetchCache.shared.snapshot(key), snap.totalLength > 0 else {
            return false
        }
        var lines = [String]()
        var body: Data?
        if let range = range, !range.isEmpty {
            let parts = range.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, let start = Int64(parts[0]), let end = Int64(parts[1]),
                  end >= start, end < snap.totalLength else { return false }
            let length = end - start + 1
            guard let data = StreamPrefetchCache.shared.read(key: key, offset: start, length: length) else {
                return false
            }
            lines.append("HTTP/1.1 206 Partial Content")
            lines.append("Content-Range: bytes \(start)-\(end)/\(snap.totalLength)")
            lines.append("Content-Length: \(length)")
            body = data
        } else if headOnly {
            lines.append("HTTP/1.1 200 OK")
            lines.append("Content-Length: \(snap.totalLength)")
        } else {
            // 无 Range 的 GET 需要整段数据，预缓冲从不整段缓存，交给网络转发
            return false
        }
        lines.append("Content-Type: \(snap.contentType ?? "application/octet-stream")")
        lines.append("Accept-Ranges: bytes")
        lines.append("Connection: close")
        let head = (lines.joined(separator: "\r\n") + "\r\n\r\n").data(using: .utf8) ?? Data()
        headerSent = true
        send(head)
        if let body = body, !headOnly { send(body) }
        closeAfterFlush()
        return true
    }

    /// 内容按 Content-Length 发完再断开本地回环连接，避免 libVLC 等不到 EOF
    private func closeAfterFlush() {
        close()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.connection.cancel()
        }
    }

    private func send(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        if closed { lock.unlock(); return }
        pending.append(data)
        lock.unlock()
        pump()
    }

    private func pump() {
        var batch = [Data]()
        lock.lock()
        while !closed, inFlight < maxInFlight, !pending.isEmpty {
            let next = pending.removeFirst()
            inFlight += 1
            batch.append(next)
        }
        lock.unlock()
        for chunk in batch { write(chunk) }
    }

    private func write(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            if error != nil { self.close(); return }
            self.lock.lock()
            self.inFlight -= 1
            self.lock.unlock()
            self.pump()
        })
    }

    func close() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        pending.removeAll()
        lock.unlock()
        if let task = task {
            ProxySession.shared.remove(task)
            task.cancel()
        }
        onClose?()
    }

    // MARK: - 转发回调（由共享 ProxySession 派发）

    func handle(response: URLResponse,
                completion: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completion(.cancel)
            close()
            return
        }
        var lines = ["HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))"]
        let fields = http.allHeaderFields
        let passThrough = ["Content-Type", "Content-Range", "Content-Length", "Accept-Ranges", "ETag", "Last-Modified"]
        for key in passThrough {
            if let value = fields[key] ?? fields[key.lowercased()] {
                lines.append("\(key): \(value)")
            }
        }
        if fields["Content-Type"] == nil && fields["content-type"] == nil {
            lines.append("Content-Type: application/octet-stream")
        }
        lines.append("Accept-Ranges: bytes")
        lines.append("Connection: close")
        let head = (lines.joined(separator: "\r\n") + "\r\n\r\n").data(using: .utf8) ?? Data()
        headerSent = true
        send(head)
        if headOnly {
            completion(.cancel)
            close()
        } else {
            completion(.allow)
        }
    }

    func handle(data: Data) {
        guard headerSent, !headOnly, !data.isEmpty else { return }
        send(data)
    }

    func handleComplete() {
        close()
    }

    func handle(challenge: URLAuthenticationChallenge,
                completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            // 与 WebDAV 会话一致：放行 NAS 常见的自签名 HTTPS 证书
            completion(.useCredential, URLCredential(trust: trust))
            return
        }
        if method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest,
           let auth = headers["Authorization"], auth.lowercased().hasPrefix("basic "),
           let decoded = Data(base64Encoded: String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
           let text = String(data: decoded, encoding: .utf8),
           let colon = text.range(of: ":") {
            let credential = URLCredential(user: String(text[..<colon.lowerBound]),
                                            password: String(text[colon.upperBound...]),
                                            persistence: .none)
            completion(.useCredential, credential)
            return
        }
        completion(.performDefaultHandling, nil)
    }
}
