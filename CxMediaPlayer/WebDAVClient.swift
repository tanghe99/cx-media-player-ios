import Foundation

struct WebDAVEntry {
    let name: String
    let isDirectory: Bool
    let size: Int64
    let href: String
    let modified: Date?
}

final class WebDAVClient {
    let baseURL: URL
    let username: String
    let password: String
    private let authHeader: String

    var authHeaders: [String: String] {
        return ["Authorization": authHeader]
    }

    /// 清洗用户输入的地址：全角转半角、去空白/零宽字符、补全协议头、兼容 webdav:// 写法。
    static func sanitizeAddress(_ input: String) -> String {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // 全角字符、全角标点归一化为半角
        value = value.precomposedStringWithCompatibilityMapping
        // 去掉所有空白字符与零宽字符（中文输入法常带入）
        let junk = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}\u{00A0}"))
        value = value.components(separatedBy: junk).joined()
        // 协议别名
        let lower = value.lowercased()
        if lower.hasPrefix("webdav://") {
            value = "http://" + value.dropFirst("webdav://".count)
        } else if lower.hasPrefix("dav://") {
            value = "http://" + value.dropFirst("dav://".count)
        } else if lower.hasPrefix("davs://") {
            value = "https://" + value.dropFirst("davs://".count)
        }
        // 没写协议头则默认 http
        if !value.contains("://") {
            value = "http://" + value
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    /// 清洗端口输入：全角数字转半角并去掉空白。
    static func sanitizePort(_ input: String) -> String {
        let value = input.precomposedStringWithCompatibilityMapping
        let junk = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}\u{00A0}"))
        return value.components(separatedBy: junk).joined()
    }

    /// 校验端口字符串，空或 1–65535 返回 true
    static func isValidPort(_ input: String) -> Bool {
        let value = sanitizePort(input)
        if value.isEmpty { return true }
        guard let num = Int(value) else { return false }
        return num >= 1 && num <= 65535
    }

    /// 统一的网络会话：允许局域网 WebDAV 常见的自签名 HTTPS 证书
    static let session: URLSession = {
        return URLSession(configuration: .default, delegate: SelfSignedSessionDelegate(), delegateQueue: nil)
    }()

    init?(host: String, port: String = "", useHTTPS: Bool = false, username: String, password: String) {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        cleanHost = cleanHost.precomposedStringWithCompatibilityMapping
        let junk = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}\u{00A0}"))
        cleanHost = cleanHost.components(separatedBy: junk).joined()
        // 如果用户把协议头也写进了主机栏，去掉它（协议由开关决定）
        if let range = cleanHost.range(of: "://") {
            cleanHost = String(cleanHost[range.upperBound...])
        }
        while cleanHost.hasPrefix("/") {
            cleanHost.removeFirst()
        }
        while cleanHost.hasSuffix("/") {
            cleanHost.removeLast()
        }
        guard !cleanHost.isEmpty else { return nil }
        let raw = "\(useHTTPS ? "https" : "http")://\(cleanHost)"
        var comps: URLComponents?
        if let c = URLComponents(string: raw) {
            comps = c
        } else if let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let c = URLComponents(string: encoded) {
            comps = c
        }
        guard var components = comps,
              let hostPart = components.host,
              !hostPart.isEmpty else {
            return nil
        }
        // 独立的端口栏优先于主机栏里可能自带的端口
        let portValue = WebDAVClient.sanitizePort(port)
        if !portValue.isEmpty {
            guard let num = Int(portValue), num >= 1, num <= 65535 else { return nil }
            components.port = num
        }
        guard let url = components.url else { return nil }
        self.baseURL = url
        self.username = username
        self.password = password
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        self.authHeader = "Basic " + token
    }

    func url(forPath path: String) -> URL {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if clean.isEmpty {
            return baseURL
        }
        var url = baseURL
        for component in clean.split(separator: "/") {
            url = url.appendingPathComponent(String(component))
        }
        return url
    }

    func list(path: String, completion: @escaping (Result<[WebDAVEntry], Error>) -> Void) {
        let baseRequestURL = url(forPath: path)
        let requestURL = URL(string: baseRequestURL.absoluteString + "/") ?? baseRequestURL
        var request = URLRequest(url: requestURL)
        request.httpMethod = "PROPFIND"
        request.timeoutInterval = 20
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:displayname/>
            <d:resourcetype/>
            <d:getcontentlength/>
            <d:getlastmodified/>
          </d:prop>
        </d:propfind>
        """
        request.httpBody = body.data(using: .utf8)

        WebDAVClient.session.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                let code = (error as NSError).code
                var message = "无法连接 \(requestURL.absoluteString)：\(error.localizedDescription)"
                if code == NSURLErrorNetworkConnectionLost || code == NSURLErrorNotConnectedToInternet || code == NSURLErrorCannotConnectToHost {
                    message += "\n如果是局域网地址，请到 设置 → 隐私与安全性 → 本地网络 中确认已允许「Cx Media」。"
                }
                let err = NSError(domain: "WebDAV", code: code,
                                  userInfo: [NSLocalizedDescriptionKey: message])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 {
                let err = NSError(domain: "WebDAV", code: status,
                                  userInfo: [NSLocalizedDescriptionKey: "WebDAV 认证失败（HTTP \(status)）"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            if status < 200 || status >= 300 {
                let err = NSError(domain: "WebDAV", code: status,
                                  userInfo: [NSLocalizedDescriptionKey: "WebDAV 服务器返回 HTTP \(status)"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            guard let data = data else {
                let err = NSError(domain: "WebDAV", code: -1,
                                  userInfo: [NSLocalizedDescriptionKey: "WebDAV 返回内容为空"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            let parser = XMLParser(data: data)
            let delegate = WebDAVParser()
            parser.delegate = delegate
            guard parser.parse() else {
                let err = NSError(domain: "WebDAV", code: -2,
                                  userInfo: [NSLocalizedDescriptionKey: "无法解析 WebDAV 目录数据"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            let requestedPath = self.normalizedPath(requestURL.path)
            var result: [WebDAVEntry] = []
            for entry in delegate.entries {
                if let resolved = URL(string: entry.href, relativeTo: self.baseURL)?.absoluteURL {
                    let entryPath = self.normalizedPath(resolved.path)
                    if entryPath == requestedPath { continue }
                }
                result.append(entry)
            }
            result.sort { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
            DispatchQueue.main.async { completion(.success(result)) }
        }.resume()
    }

    /// 把本地文件 PUT 上传到 WebDAV 目录。用 uploadTask(fromFile:) 流式发送，
    /// 4K 视频等大文件不会一次性读进内存；自签证书由专用 delegate 放行。
    func upload(fileURL: URL, fileName: String, toPath path: String,
                progress: @escaping (Double) -> Void,
                completion: @escaping (Result<Void, Error>) -> Void) {
        let target = url(forPath: path.isEmpty ? fileName : path + "/" + fileName)
        var request = URLRequest(url: target)
        request.httpMethod = "PUT"
        request.timeoutInterval = 3600
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let delegate = WebDAVUploadDelegate(progress: progress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        let task = session.uploadTask(with: request, fromFile: fileURL) { _, response, error in
            defer { session.invalidateAndCancel() }
            let finish: (Result<Void, Error>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            if let error = error {
                finish(.failure(NSError(domain: "WebDAV", code: (error as NSError).code,
                                       userInfo: [NSLocalizedDescriptionKey: "上传失败：\(error.localizedDescription)"])))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 201 Created / 204 No Content / 200 OK 都是 WebDAV PUT 的成功响应
            guard (200...299).contains(status) else {
                finish(.failure(NSError(domain: "WebDAV", code: status,
                                       userInfo: [NSLocalizedDescriptionKey: "服务器拒绝上传（HTTP \(status)），请确认该目录允许写入"])))
                return
            }
            finish(.success(Void()))
        }
        task.resume()
    }

    // MARK: - 文件管理（删除 / 重命名 / 移动 / 复制 / 新建文件夹）

    /// 通用 DAV 写操作：DELETE / MOVE / COPY / MKCOL 都走同一个已验证鉴权与自签证书的会话
    private func performDAV(method: String, path: String,
                             extraHeaders: [String: String] = [:],
                             completion: @escaping (Result<Void, Error>) -> Void) {
        let target = url(forPath: path)
        var request = URLRequest(url: target)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        WebDAVClient.session.dataTask(with: request) { _, response, error in
            let finish: (Result<Void, Error>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            if let error = error {
                finish(.failure(NSError(domain: "WebDAV", code: (error as NSError).code,
                                        userInfo: [NSLocalizedDescriptionKey: "\(method) 失败：\(error.localizedDescription)"])))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 200/201/204/207 都是 DAV 写操作的常见成功码
            guard (200...299).contains(status) else {
                let hint = status == 403 || status == 405 ? "，请确认该目录允许写入/删除" : ""
                finish(.failure(NSError(domain: "WebDAV", code: status,
                                        userInfo: [NSLocalizedDescriptionKey: "服务器拒绝\(method)（HTTP \(status)）\(hint)"])))
                return
            }
            finish(.success(Void()))
        }.resume()
    }

    /// 删除文件或目录（目录会连同内容一起删除，调用方需先确认）
    func delete(path: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performDAV(method: "DELETE", path: path, completion: completion)
    }

    /// 重命名 / 移动：Destination 必须是完整的绝对 URL
    func move(fromPath: String, toPath: String,
              completion: @escaping (Result<Void, Error>) -> Void) {
        let destination = url(forPath: toPath).absoluteString
        performDAV(method: "MOVE", path: fromPath,
                   extraHeaders: ["Destination": destination, "Overwrite": "F"],
                   completion: completion)
    }

    func copy(fromPath: String, toPath: String,
              completion: @escaping (Result<Void, Error>) -> Void) {
        let destination = url(forPath: toPath).absoluteString
        performDAV(method: "COPY", path: fromPath,
                   extraHeaders: ["Destination": destination, "Overwrite": "F"],
                   completion: completion)
    }

    /// 在当前目录下新建子目录
    func createDirectory(name: String, inPath path: String,
                         completion: @escaping (Result<Void, Error>) -> Void) {
        let full = path.isEmpty ? name : path + "/" + name
        performDAV(method: "MKCOL", path: full, completion: completion)
    }

    private func normalizedPath(_ path: String) -> String {
        var value = path.removingPercentEncoding ?? path
        while value.count > 1 && value.hasSuffix("/") {
            value.removeLast()
        }
        if value.isEmpty { value = "/" }
        return value
    }
}

private final class WebDAVParser: NSObject, XMLParserDelegate {
    var entries: [WebDAVEntry] = []

    private var inResponse = false
    private var currentText = ""
    private var displayName = ""
    private var href = ""
    private var isDirectory = false
    private var size: Int64 = 0
    private var modified: Date?
    private static let dateFormatters: [DateFormatter] = {
        let formats = ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"]
        return formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            return formatter
        }
    }()

    private func parseDate(_ text: String) -> Date? {
        for formatter in WebDAVParser.dateFormatters {
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    private func localName(_ name: String) -> String {
        if let index = name.lastIndex(of: ":") {
            return String(name[name.index(after: index)...]).lowercased()
        }
        return name.lowercased()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        let name = localName(elementName)
        currentText = ""
        if name == "response" {
            inResponse = true
            displayName = ""
            href = ""
            isDirectory = false
            size = 0
            modified = nil
        } else if inResponse && name == "collection" {
            isDirectory = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inResponse {
            currentText += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = localName(elementName)
        defer { currentText = "" }
        guard inResponse else { return }
        switch name {
        case "displayname":
            displayName = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        case "href":
            href = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        case "getcontentlength":
            size = Int64(currentText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        case "getlastmodified":
            modified = parseDate(currentText.trimmingCharacters(in: .whitespacesAndNewlines))
        case "response":
            var finalName = displayName
            if finalName.isEmpty {
                let decoded = href.removingPercentEncoding ?? href
                finalName = decoded.split(separator: "/").last.map(String.init) ?? ""
            }
            if !finalName.isEmpty && !href.isEmpty {
                entries.append(WebDAVEntry(name: finalName, isDirectory: isDirectory, size: size, href: href, modified: modified))
            }
            inResponse = false
        default:
            break
        }
    }
}

/// 上传会话专用 delegate：放行自签证书并回报上传进度。
private final class WebDAVUploadDelegate: NSObject, URLSessionTaskDelegate {
    private let progress: (Double) -> Void

    init(progress: @escaping (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let ratio = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        DispatchQueue.main.async { self.progress(min(1, max(0, ratio))) }
    }

    private func handle(_ challenge: URLAuthenticationChallenge,
                        _ completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }
}

/// 接受局域网设备（路由器/NAS）常见的自签名 HTTPS 证书。
final class SelfSignedSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    private func handle(_ challenge: URLAuthenticationChallenge, _ completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }
}
