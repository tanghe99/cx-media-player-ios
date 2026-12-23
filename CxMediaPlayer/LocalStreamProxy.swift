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

    /// 启动（或复用）代理并返回本地地址；回调在主线程
    func prepare(remoteURL: URL, headers: [String: String], completion: @escaping (URL?) -> Void) {
        queue.async {
            self.targetURL = remoteURL
            self.targetHeaders = headers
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
        let name = targetURL?.lastPathComponent ?? "video"
        return URL(string: "http://127.0.0.1:\(port)/\(name)")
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
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    private let lock = NSLock()
    private var handlers: [Int: ProxyConnection] = [:]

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

    private func handler(for task: URLSessionTask) -> ProxyConnection? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let handler = handler(for: dataTask) else {
            completionHandler(.cancel)
            return
        }
        handler.handle(response: response, completion: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(for: dataTask)?.handle(data: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let handler = handler(for: task) else { return }
        remove(task)
        handler.handleComplete()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let handler = handler(for: task) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        handler.handle(challenge: challenge, completion: completionHandler)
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
    /// 发送背压：一次只投递一个数据块，避免 4K 高码率下 NWConnection 缓冲无限堆积
    private var pending = [Data]()
    private var sending = false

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
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 60
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let range = range { request.setValue("bytes=" + range, forHTTPHeaderField: "Range") }
        task = ProxySession.shared.dataTask(request, handler: self)
        task?.resume()
    }

    private func send(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        if closed { lock.unlock(); return }
        pending.append(data)
        if sending { lock.unlock(); return }
        sending = true
        let next = pending.removeFirst()
        lock.unlock()
        write(next)
    }

    private func write(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            if error != nil { self.close(); return }
            self.lock.lock()
            if self.closed || self.pending.isEmpty {
                self.sending = false
                self.lock.unlock()
                return
            }
            let next = self.pending.removeFirst()
            self.lock.unlock()
            self.write(next)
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
