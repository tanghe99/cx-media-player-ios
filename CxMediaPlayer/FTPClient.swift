import Foundation

/// 轻量 FTP 客户端：控制连接 + PASV 数据连接，实现列目录与下载到缓存。
/// 只依赖 Foundation，无需第三方库；媒体播放仍由 libVLC 直接用 ftp:// 边下边播。
final class FTPClient {
    let location: NetworkLocation

    init(location: NetworkLocation) {
        self.location = location
    }

    private var port: Int { Int(location.port).map { $0 > 0 ? $0 : 21 } ?? 21 }

    func remoteURL(path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "ftp"
        comps.host = location.host
        if !location.port.isEmpty { comps.port = Int(location.port) }
        if !location.username.isEmpty {
            comps.user = location.username
            comps.password = location.password
        }
        var full = "/"
        if !location.share.isEmpty { full += location.share.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        if !path.isEmpty {
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !clean.isEmpty {
                if full == "/" { full = "/" + clean } else { full += "/" + clean }
            }
        }
        comps.path = full
        return comps.url
    }

    /// 目录在 FTP 上的路径（相对位置配置里的初始目录之后）
    private func serverPath(_ path: String) -> String {
        let base = location.share.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.isEmpty { return "/" + clean }
        if clean.isEmpty { return "/" + base }
        return "/" + base + "/" + clean
    }

    // MARK: - 控制连接

    private final class Control {
        let input: InputStream
        let output: OutputStream

        init(host: String, port: Int) throws {
            var inputStream: InputStream?
            var outputStream: OutputStream?
            Stream.getStreamsToHost(withName: host, port: port,
                                    inputStream: &inputStream, outputStream: &outputStream)
            guard let i = inputStream, let o = outputStream else {
                throw NSError(domain: "FTPClient", code: 2,
                               userInfo: [NSLocalizedDescriptionKey: "无法连接到 FTP 服务器"])
            }
            input = i
            output = o
            i.open()
            o.open()
            // 等待欢迎信息
            _ = readResponse()
        }

        func close() {
            _ = command("QUIT")
            input.close()
            output.close()
        }

        func readLine() -> String? {
            var data = Data()
            var byte: UInt8 = 0
            while true {
                let count = input.read(&byte, maxLength: 1)
                if count <= 0 { return data.isEmpty ? nil : decode(data) }
                if byte == 0x0A { return decode(data) }
                if byte != 0x0D { data.append(byte) }
                if data.count > 8192 { return decode(data) }
            }
        }

        private func decode(_ data: Data) -> String {
            if let text = String(data: data, encoding: .utf8) { return text }
            if let text = String(data: data, encoding: .isoLatin1) { return text }
            return String(decoding: data, as: UTF8.self)
        }

        /// 读取完整响应（支持多行 1xx/2xx 开头，直到状态码行末不是 '-'）
        func readResponse() -> (code: Int, text: String) {
            var last = ""
            var code = 0
            while let line = readLine() {
                last = line
                let prefix = line.prefix(3)
                code = Int(prefix) ?? 0
                if line.count > 3 {
                    let fourth = line[line.index(line.startIndex, offsetBy: 3)]
                    if fourth != "-" { break }
                } else { break }
            }
            return (code, last)
        }

        func command(_ text: String) -> (code: Int, text: String) {
            guard let data = (text + "\r\n").data(using: .utf8) else { return (0, "") }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                var sent = 0
                while sent < raw.count {
                    let n = output.write(base.advanced(by: sent), maxLength: raw.count - sent)
                    if n <= 0 { break }
                    sent += n
                }
            }
            return readResponse()
        }

        /// 打开 PASV 数据连接
        func passiveData() -> InputStream? {
            let response = command("PASV")
            guard response.code == 227 else { return nil }
            guard let open = response.text.range(of: "("),
                  let close = response.text.range(of: ")", range: open.upperBound..<response.text.endIndex) else { return nil }
            let parts = response.text[open.upperBound..<close.lowerBound]
                .split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count >= 6 else { return nil }
            let host = parts[0...3].map(String.init).joined(separator: ".")
            let port = parts[4] * 256 + parts[5]
            var stream: InputStream?
            Stream.getStreamsToHost(withName: host, port: port,
                                   inputStream: &stream, outputStream: nil)
            stream?.open()
            return stream
        }
    }

    private func openControl() throws -> Control {
        let control = try Control(host: location.host, port: port)
        let user = location.username.isEmpty ? "anonymous" : location.username
        let pass = location.password.isEmpty ? "anonymous@" : location.password
        let userResult = control.command("USER \(user)")
        guard userResult.code == 331 || userResult.code == 230 else {
            control.close()
            throw NSError(domain: "FTPClient", code: 3,
                         userInfo: [NSLocalizedDescriptionKey: "FTP 用户名被拒绝：\(userResult.text)"])
        }
        if userResult.code == 331 {
            let passResult = control.command("PASS \(pass)")
            guard passResult.code == 230 else {
                control.close()
                throw NSError(domain: "FTPClient", code: 3,
                             userInfo: [NSLocalizedDescriptionKey: "FTP 账号或密码错误：\(passResult.text)"])
            }
        }
        _ = control.command("TYPE I")
        return control
    }

    // MARK: - 列目录

    func listDirectory(path: String, completion: @escaping (Result<[RemoteEntry], Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let control = try self.openControl()
                defer { control.close() }
                let target = self.serverPath(path)
                let cwd = control.command("CWD \(target)")
                guard cwd.code == 250 || cwd.code == 200 else {
                    throw NSError(domain: "FTPClient", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "无法进入目录：\(cwd.text)"])
                }
                guard let data = control.passiveData() else {
                    throw NSError(domain: "FTPClient", code: 5,
                                  userInfo: [NSLocalizedDescriptionKey: "服务器不支持被动模式(PASV)，请检查 FTP 配置"])
                }
                // 先发 LIST，再读数据连接，最后读控制连接的完成响应
                _ = control.command("LIST") // 注意：LIST 的首行响应会在数据结束后到达
                var buffer = Data()
                var chunk = [UInt8](repeating: 0, count: 8192)
                while data.hasBytesAvailable || data.streamStatus == .open {
                    let n = data.read(&chunk, maxLength: chunk.count)
                    if n > 0 { buffer.append(contentsOf: chunk[0..<n]) }
                    else if n < 0 { break }
                    else { break }
                }
                data.close()
                _ = control.readResponse()

                guard let text = String(data: buffer, encoding: .utf8)
                        ?? String(data: buffer, encoding: .isoLatin1) else {
                    throw NSError(domain: "FTPClient", code: 6,
                                  userInfo: [NSLocalizedDescriptionKey: "无法解析 FTP 目录列表"])
                }
                var entries: [RemoteEntry] = []
                for rawLine in text.split(separator: "\n") {
                    let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !line.isEmpty, !line.hasPrefix("total ") else { continue }
                    guard let parsed = Self.parseListLine(line) else { continue }
                    guard parsed.name != "." && parsed.name != ".." else { continue }
                    let childPath = path.isEmpty ? parsed.name
                        : path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + parsed.name
                    guard let url = self.remoteURL(path: childPath) else { continue }
                    entries.append(RemoteEntry(name: parsed.name,
                                               isDirectory: parsed.isDirectory,
                                               size: parsed.size,
                                               modified: parsed.modified,
                                               url: url))
                }
                DispatchQueue.main.async { completion(.success(entries)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// 解析 UNIX `ls -l` 与 Windows IIS/DOS 两种 LIST 格式
    private static func parseListLine(_ line: String) -> (name: String, isDirectory: Bool, size: Int64, modified: Date?)? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if parts.count >= 9, parts[0].count >= 10, parts[0].first == "-" || parts[0].first == "d" || parts[0].first == "l" {
            let isDir = parts[0].first == "d" || parts[0].first == "l"
            let size = Int64(parts[4]) ?? 0
            let name = parts[8...].joined(separator: " ")
            let month = parts[5], day = parts[6], timeOrYear = parts[7]
            var date: Date?
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            let year = Calendar(identifier: .gregorian).component(.year, from: Date())
            if timeOrYear.contains(":") {
                formatter.dateFormat = "MMM d yyyy HH:mm"
                date = formatter.date(from: "\(month) \(day) \(year) \(timeOrYear)")
            } else {
                formatter.dateFormat = "MMM d yyyy"
                date = formatter.date(from: "\(month) \(day) \(timeOrYear)")
            }
            return (name, isDir, size, date)
        }
        // Windows: 12-23-26  11:05AM      12345 filename
        if parts.count >= 4, parts[0].contains("-") || parts[0].contains("/") {
            let isDir = parts[2] == "<DIR>"
            let size = Int64(parts[2]) ?? 0
            let name = parts[3...].joined(separator: " ")
            guard !name.isEmpty else { return nil }
            return (name, isDir, size, nil)
        }
        return nil
    }

    // MARK: - 下载到缓存

    func download(path: String, to localURL: URL, completion: @escaping (Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let control = try self.openControl()
                defer { control.close() }
                guard let data = control.passiveData() else {
                    throw NSError(domain: "FTPClient", code: 5,
                                  userInfo: [NSLocalizedDescriptionKey: "服务器不支持被动模式(PASV)"])
                }
                let target = self.serverPath(path)
                // RETR 的 1xx 响应由 readResponse 读取
                let sent = control.command("RETR \(target)")
                guard sent.code == 150 || sent.code == 125 || sent.code == 226 else {
                    data.close()
                    throw NSError(domain: "FTPClient", code: 7,
                                  userInfo: [NSLocalizedDescriptionKey: "无法下载文件：\(sent.text)"])
                }
                FileManager.default.createFile(atPath: localURL.path, contents: nil)
                guard let handle = try? FileHandle(forWritingTo: localURL) else {
                    data.close()
                    throw NSError(domain: "FTPClient", code: 8,
                                  userInfo: [NSLocalizedDescriptionKey: "无法写入缓存文件"])
                }
                var chunk = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = data.read(&chunk, maxLength: chunk.count)
                    if n > 0 { handle.write(Data(chunk[0..<n])) }
                    else { break }
                }
                try? handle.close()
                data.close()
                _ = control.readResponse()
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }
}
