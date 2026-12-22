import Foundation
import Network

/// 本机回环 HTTP 代理。
/// AVPlayer 无法可靠地携带 WebDAV 的 Basic 鉴权头，也不接受局域网常见的自签名 HTTPS 证书，
/// 因此把远程媒体地址转换成 http://127.0.0.1:port/<token>，由 App 内部以允许自签名证书的会话拉取后转发。
final class LocalMediaProxy {
    static let shared = LocalMediaProxy()

    private struct Entry {
        let url: URL
        let headers: [String: String]
    }

    private let queue = DispatchQueue(label: "com.alphainventor.cxmediaplayer.localproxy")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var entries: [String: Entry] = [:]
    private var waiters: [(UInt16?) -> Void] = []
    private var starting = false

    private init() {}

    /// 为远程媒体生成可供 AVPlayer 播放的本机地址。
    func localURL(for remoteURL: URL, headers: [String: String], completion: @escaping (URL?) -> Void) {
        queue.async {
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            self.entries[token] = Entry(url: remoteURL, headers: headers)
            self.ensureListener { port in
                DispatchQueue.main.async {
                    if let port = port, let url = URL(string: "http://127.0.0.1:\(port)/\(token)") {
                        completion(url)
                    } else {
                        completion(nil)
                    }
                }
            }
        }
    }

    private func ensureListener(_ completion: @escaping (UInt16?) -> Void) {
        if port != 0 {
            completion(port)
            return
        }
        waiters.append(completion)
        if starting { return }
        starting = true
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: parameters)
            listener = newListener
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    self.port = newListener.port?.rawValue ?? 0
                    self.starting = false
                    let callbacks = self.waiters
                    self.waiters = []
                    let result: UInt16? = self.port == 0 ? nil : self.port
                    callbacks.forEach { $0(result) }
                case .failed, .cancelled:
                    self.starting = false
                    self.port = 0
                    self.listener = nil
                    let callbacks = self.waiters
                    self.waiters = []
                    callbacks.forEach { $0(nil) }
                default:
                    break
                }
            }
            newListener.start(queue: queue)
        } catch {
            starting = false
            let callbacks = waiters
            waiters = []
            callbacks.forEach { $0(nil) }
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveHead(connection, buffer: Data())
    }

    private func receiveHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data = data {
                accumulated.append(data)
            }
            if let range = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headData = accumulated.subdata(in: 0..<range.lowerBound)
                self.handleRequest(headData, connection: connection)
                return
            }
            if isComplete || error != nil || accumulated.count > 65536 {
                connection.cancel()
                return
            }
            self.receiveHead(connection, buffer: accumulated)
        }
    }

    private func handleRequest(_ headData: Data, connection: NWConnection) {
        guard let text = String(data: headData, encoding: .utf8) ?? String(data: headData, encoding: .isoLatin1) else {
            sendSimpleError(connection, status: 400, reason: "Bad Request")
            return
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else {
            sendSimpleError(connection, status: 400, reason: "Bad Request")
            return
        }
        let parts = first.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            sendSimpleError(connection, status: 400, reason: "Bad Request")
            return
        }
        let method = String(parts[0]).uppercased()
        var target = String(parts[1])
        if let queryIndex = target.firstIndex(of: "?") {
            target = String(target[..<queryIndex])
        }
        let token = target.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let entry = entries[token] else {
            sendSimpleError(connection, status: 404, reason: "Not Found")
            return
        }
        var rangeValue: String?
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            if key == "range" {
                rangeValue = value
            }
        }
        var request = URLRequest(url: entry.url)
        request.httpMethod = method == "HEAD" ? "HEAD" : "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 60
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in entry.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let rangeValue = rangeValue {
            request.setValue(rangeValue, forHTTPHeaderField: "Range")
        }
        let streamer = ProxyStreamer(connection: connection, method: request.httpMethod ?? "GET")
        streamer.start(request: request)
    }

    private func sendSimpleError(_ connection: NWConnection, status: Int, reason: String) {
        let bodyData = Data("\(status) \(reason)".utf8)
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data()
        if let headerData = header.data(using: .utf8) {
            payload.append(headerData)
        }
        payload.append(bodyData)
        connection.send(content: payload, contentLength: payload.count, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

private final class ProxyStreamer: NSObject, URLSessionDataDelegate {
    private let connection: NWConnection
    private let method: String
    private let session: URLSession
    private var task: URLSessionDataTask?
    private var responseHeaderSent = false
    private var finished = false
    private var selfRetain: ProxyStreamer?

    init(connection: NWConnection, method: String) {
        self.connection = connection
        self.method = method.uppercased()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.session = URLSession(configuration: config, delegate: SelfSignedSessionDelegate(), delegateQueue: nil)
        super.init()
    }

    func start(request: URLRequest) {
        selfRetain = self
        let dataTask = session.dataTask(with: request)
        task = dataTask
        dataTask.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish()
            return
        }
        var contentType = "application/octet-stream"
        var contentLength: String?
        var contentRange: String?
        for (key, value) in http.allHeaderFields {
            let name = (key as? String ?? "").lowercased()
            let text = "\(value)"
            switch name {
            case "content-type":
                contentType = text
            case "content-length":
                contentLength = text
            case "content-range":
                contentRange = text
            default:
                break
            }
        }
        let status = http.statusCode
        var head = "HTTP/1.1 \(status) \(ProxyStreamer.reasonPhrase(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        if let contentLength = contentLength {
            head += "Content-Length: \(contentLength)\r\n"
        }
        if let contentRange = contentRange {
            head += "Content-Range: \(contentRange)\r\n"
        }
        head += "Accept-Ranges: bytes\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        let headData = Data(head.utf8)
        responseHeaderSent = true
        connection.send(content: headData, completion: .contentProcessed { _ in })
        if method == "HEAD" {
            completionHandler(.cancel)
            finish()
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard responseHeaderSent, !data.isEmpty else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish()
    }

    private func finish() {
        if finished { return }
        finished = true
        task?.cancel()
        session.finishTasksAndInvalidate()
        let target = connection
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) {
            target.send(content: nil, contentLength: 0, isComplete: true, completion: .contentProcessed { _ in
                target.cancel()
            })
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.selfRetain = nil
        }
    }

    private static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200:
            return "OK"
        case 206:
            return "Partial Content"
        case 304:
            return "Not Modified"
        case 401:
            return "Unauthorized"
        case 403:
            return "Forbidden"
        case 404:
            return "Not Found"
        case 416:
            return "Range Not Satisfiable"
        default:
            return (status >= 200 && status < 300) ? "OK" : "Error"
        }
    }
}
