import Foundation
import AVFoundation
import UniformTypeIdentifiers

/// 通过 AVAssetResourceLoader 实现 WebDAV 视频的边下边播。
/// AVPlayer 自己无法携带 Basic 鉴权头，也不信任 NAS 常见的自签名 HTTPS 证书；
/// 这里把视频地址换成自定义 scheme，由本类接管 AVPlayer 发出的字节区间请求，
/// 使用放行自签证书的 URLSession 向真实地址请求对应 Range 并回填数据，首帧无需等待整段下载。
final class WebDAVResourceLoader: NSObject, AVAssetResourceLoaderDelegate {

    static let scheme = "cxstream"

    let queue = DispatchQueue(label: "com.alphainventor.cxmediaplayer.avresource")
    private let remoteURL: URL
    private let headers: [String: String]
    private var tasks: [ObjectIdentifier: StreamTask] = [:]

    init(remoteURL: URL, headers: [String: String]) {
        self.remoteURL = remoteURL
        self.headers = headers
        super.init()
    }

    /// 生成接管流式请求的 AVURLAsset 与对应的 loader（调用方需强引用 loader）。
    static func makeAsset(remoteURL: URL, headers: [String: String]) -> (AVURLAsset, WebDAVResourceLoader)? {
        guard var comps = URLComponents(url: remoteURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = scheme
        guard let customURL = comps.url else { return nil }
        let asset = AVURLAsset(url: customURL)
        let loader = WebDAVResourceLoader(remoteURL: remoteURL, headers: headers)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        return (asset, loader)
    }

    func cancelAll() {
        queue.async {
            for task in self.tasks.values {
                task.cancel()
            }
            self.tasks.removeAll()
        }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let task = StreamTask(loadingRequest: loadingRequest, remoteURL: remoteURL, headers: headers)
        task.onFinish = { [weak self] in
            self?.queue.async {
                self?.tasks.removeValue(forKey: key)
            }
        }
        tasks[key] = task
        task.start()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        if let task = tasks.removeValue(forKey: key) {
            task.cancel()
        }
    }
}

private final class StreamTask: NSObject, URLSessionDataDelegate {
    private let loadingRequest: AVAssetResourceLoadingRequest
    private let remoteURL: URL
    private let headers: [String: String]
    var onFinish: (() -> Void)?

    private let workQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.alphainventor.cxmediaplayer.streamtask"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false
    private var notifiedFinish = false
    private var isHeadOnly = false

    private var requestedOffset: Int64 = 0
    private var requestedLength: Int64 = 0
    private var requestsToEnd = false

    private var skipBytes: Int64 = 0
    private var remainingBytes: Int64 = -1

    /// 单次 Range 请求上限：4K 原片常达数 GB，AVPlayer 的"读到文件末尾"请求
    /// 若一次拉完整个文件会耗尽缓冲与内存，这里按块响应，播到哪取到哪。
    /// 2MB 小块让首帧更快拿到数据（8MB 时每个请求都要下满才回填）
    private static let maxChunkBytes: Int64 = 2 * 1024 * 1024

    init(loadingRequest: AVAssetResourceLoadingRequest, remoteURL: URL, headers: [String: String]) {
        self.loadingRequest = loadingRequest
        self.remoteURL = remoteURL
        self.headers = headers
        if let dataRequest = loadingRequest.dataRequest {
            self.requestedOffset = dataRequest.requestedOffset
            self.requestedLength = Int64(dataRequest.requestedLength)
            self.requestsToEnd = dataRequest.requestsAllDataToEndOfResource
        } else {
            self.isHeadOnly = true
        }
        super.init()
    }

    func start() {
        workQueue.addOperation { [weak self] in
            self?.beginRequest()
        }
    }

    func cancel() {
        workQueue.addOperation { [weak self] in
            guard let self = self else { return }
            self.finished = true
            self.task?.cancel()
            self.session?.invalidateAndCancel()
            self.session = nil
            self.notifyFinish()
        }
    }

    private func beginRequest() {
        guard !finished else { return }
        // 上一条视频播放期间已预缓冲的字节：命中就直接本地回填，首帧零网络 RTT
        let cacheKey = StreamPrefetchCache.key(remoteURL: remoteURL, headers: headers)
        if serveFromCache(key: cacheKey) { return }
        var request = URLRequest(url: remoteURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 60
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        // 探测文件信息用 1 字节 Range（比 HEAD 兼容性更好，可拿到 Content-Range 总长）
        if isHeadOnly {
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
            remainingBytes = 2
        } else {
            let length: Int64
            if requestsToEnd || requestedLength <= 0 {
                length = StreamTask.maxChunkBytes
            } else {
                length = min(requestedLength, StreamTask.maxChunkBytes)
            }
            let end = requestedOffset + length - 1
            request.setValue("bytes=\(requestedOffset)-\(end)", forHTTPHeaderField: "Range")
            remainingBytes = length
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config, delegate: self, delegateQueue: workQueue)
        self.session = session
        let dataTask = session.dataTask(with: request)
        self.task = dataTask
        dataTask.resume()
    }

    /// 只有请求区间被预缓冲完整覆盖才命中；未命中返回 false 走原网络路径
    private func serveFromCache(key: String) -> Bool {
        guard let snap = StreamPrefetchCache.shared.snapshot(key), snap.totalLength > 0 else {
            return false
        }
        if isHeadOnly {
            if let info = loadingRequest.contentInformationRequest {
                info.contentType = StreamTask.uti(fromString: snap.contentType, url: remoteURL)
                info.isByteRangeAccessSupported = true
                info.contentLength = snap.totalLength
            }
            loadingRequest.finishLoading()
            notifyFinish()
            return true
        }
        let length: Int64
        if requestsToEnd || requestedLength <= 0 {
            length = StreamTask.maxChunkBytes
        } else {
            length = min(requestedLength, StreamTask.maxChunkBytes)
        }
        guard let payload = StreamPrefetchCache.shared.read(key: key,
                                                            offset: requestedOffset,
                                                            length: length) else { return false }
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = StreamTask.uti(fromString: snap.contentType, url: remoteURL)
            info.isByteRangeAccessSupported = true
            info.contentLength = snap.totalLength
        }
        loadingRequest.dataRequest?.respond(with: payload)
        loadingRequest.finishLoading()
        notifyFinish()
        return true
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !finished else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            finishWithError("无效的服务器响应")
            completionHandler(.cancel)
            return
        }
        let status = http.statusCode
        if status == 401 || status == 403 {
            finishWithError("WebDAV 认证失败（HTTP \(status)）")
            completionHandler(.cancel)
            return
        }
        if status < 200 || status >= 300 {
            finishWithError("服务器返回 HTTP \(status)")
            completionHandler(.cancel)
            return
        }

        var total: Int64 = 0
        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            let totalText = contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            total = Int64(totalText) ?? 0
        }
        if total <= 0, status == 200,
           let lengthText = http.value(forHTTPHeaderField: "Content-Length"),
           let length = Int64(lengthText) {
            total = length
        }
        if total <= 0 && http.expectedContentLength > 0 {
            total = http.expectedContentLength
        }

        if let info = loadingRequest.contentInformationRequest {
            // AVFoundation 需要 UTI（如 public.mpeg-4），传 MIME 会导致部分 4K/HEVC 容器识别失败
            info.contentType = StreamTask.uti(from: http, url: remoteURL)
            info.isByteRangeAccessSupported = true
            if total > 0 {
                info.contentLength = total
            }
        }

        if isHeadOnly {
            finished = true
            loadingRequest.finishLoading()
            completionHandler(.cancel)
            session.finishTasksAndInvalidate()
            notifyFinish()
            return
        }
        // 服务器忽略 Range 返回 200 时，需要丢弃 offset 之前的数据
        if status == 200 && requestedOffset > 0 {
            skipBytes = requestedOffset
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
        var payload = data
        if skipBytes > 0 {
            if Int64(payload.count) <= skipBytes {
                skipBytes -= Int64(payload.count)
                return
            }
            payload = payload.subdata(in: Int(skipBytes)..<payload.count)
            skipBytes = 0
        }
        if remainingBytes >= 0 {
            if remainingBytes == 0 {
                finishLoadingSuccess()
                return
            }
            if Int64(payload.count) > remainingBytes {
                payload = Data(payload.prefix(Int(remainingBytes)))
            }
            remainingBytes -= Int64(payload.count)
        }
        if !payload.isEmpty {
            loadingRequest.dataRequest?.respond(with: payload)
        }
        if remainingBytes == 0 {
            finishLoadingSuccess()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        guard !finished else { return }
        if let error = error {
            let ns = error as NSError
            if ns.code == NSURLErrorCancelled { return }
            finishWithError(error.localizedDescription)
        } else {
            finished = true
            loadingRequest.finishLoading()
            notifyFinish()
        }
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

    // MARK: - Helpers

    private func finishLoadingSuccess() {
        guard !finished else { return }
        finished = true
        loadingRequest.finishLoading()
        task?.cancel()
        session?.finishTasksAndInvalidate()
        notifyFinish()
    }

    private func finishWithError(_ message: String) {
        guard !finished else { return }
        finished = true
        let error = NSError(domain: "WebDAVStream", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
        loadingRequest.finishLoading(with: error)
        task?.cancel()
        session?.finishTasksAndInvalidate()
        notifyFinish()
    }

    private func notifyFinish() {
        guard !notifiedFinish else { return }
        notifiedFinish = true
        let callback = onFinish
        onFinish = nil
        callback?()
    }

    private static func uti(from http: HTTPURLResponse, url: URL) -> String {
        return uti(fromString: http.value(forHTTPHeaderField: "Content-Type"), url: url)
    }

    /// 预缓冲命中路径没有 HTTPURLResponse，用缓存里记的 MIME 推导 UTI
    private static func uti(fromString contentType: String?, url: URL) -> String {
        let mime = (contentType ?? "").components(separatedBy: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if !mime.isEmpty, mime != "application/octet-stream", mime != "binary/octet-stream",
           let type = UTType(mimeType: mime) {
            return type.identifier
        }
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()) {
            return type.identifier
        }
        return UTType.mpeg4Movie.identifier
    }

    private static func mimeType(from http: HTTPURLResponse, url: URL) -> String {
        if let raw = http.value(forHTTPHeaderField: "Content-Type") {
            let mime = raw.components(separatedBy: ";").first?
                .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            if !mime.isEmpty && mime != "application/octet-stream" && mime != "binary/octet-stream" {
                return mime
            }
        }
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v":
            return "video/mp4"
        case "mov":
            return "video/quicktime"
        case "m4a":
            return "audio/mp4"
        case "mp3":
            return "audio/mpeg"
        case "ts", "m2ts", "mts":
            return "video/mp2t"
        case "3gp", "3g2":
            return "video/3gpp"
        case "webm":
            return "video/webm"
        case "mkv":
            return "video/x-matroska"
        case "avi":
            return "video/x-msvideo"
        default:
            return "video/mp4"
        }
    }
}
