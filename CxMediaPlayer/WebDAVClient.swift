import Foundation

struct WebDAVEntry {
    let name: String
    let isDirectory: Bool
    let size: Int64
    let href: String
}

final class WebDAVClient {
    let baseURL: URL
    let username: String
    let password: String
    private let authHeader: String

    var authHeaders: [String: String] {
        return ["Authorization": authHeader]
    }

    init?(baseURLString: String, username: String, password: String) {
        var value = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") {
            value.removeLast()
        }
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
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
          </d:prop>
        </d:propfind>
        """
        request.httpBody = body.data(using: .utf8)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async { completion(.failure(error)) }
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
        case "response":
            var finalName = displayName
            if finalName.isEmpty {
                let decoded = href.removingPercentEncoding ?? href
                finalName = decoded.split(separator: "/").last.map(String.init) ?? ""
            }
            if !finalName.isEmpty && !href.isEmpty {
                entries.append(WebDAVEntry(name: finalName, isDirectory: isDirectory, size: size, href: href))
            }
            inResponse = false
        default:
            break
        }
    }
}
