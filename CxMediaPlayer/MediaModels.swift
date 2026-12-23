import UIKit
import Foundation
import ImageIO

enum MediaKind {
    case image
    case video
}

struct MediaItem {
    let name: String
    let kind: MediaKind
    let localURL: URL?
    let remoteURL: URL?
    let headers: [String: String]
    let size: Int64
}

struct FileEntry {
    let name: String
    let isDirectory: Bool
    let size: Int64
    let kind: MediaKind?
    let localURL: URL?
    let remoteURL: URL?
    let headers: [String: String]
    let modified: Date?

    init(name: String, isDirectory: Bool, size: Int64, kind: MediaKind?,
         localURL: URL?, remoteURL: URL?, headers: [String: String], modified: Date? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.kind = kind
        self.localURL = localURL
        self.remoteURL = remoteURL
        self.headers = headers
        self.modified = modified
    }

    func mediaItem() -> MediaItem? {
        guard let kind = kind else { return nil }
        return MediaItem(name: name, kind: kind, localURL: localURL, remoteURL: remoteURL, headers: headers, size: size)
    }
}

enum MediaTypes {
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "bmp",
        "heic", "heif", "avif", "tif", "tiff"
    ]

    private static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "3gp", "3g2", "webm", "mkv", "avi", "flv",
        "ts", "m2ts", "mts", "mpg", "mpeg", "wmv", "rm", "rmvb", "asf",
        "vob", "ogv", "f4v", "hevc", "divx", "m2v"
    ]

    /// AVFoundation 无法解码（或 4K 高码率下表现差）的容器，交给 VLC
    private static let vlcOnlyExtensions: Set<String> = [
        "webm", "mkv", "avi", "flv", "wmv", "rm", "rmvb", "asf", "vob", "ogv",
        "f4v", "ts", "m2ts", "mts", "mpg", "mpeg", "divx", "m2v", "hevc"
    ]

    static func kind(forName name: String) -> MediaKind? {
        let ext = (name as NSString).pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }
        return nil
    }

    static func requiresVLC(forName name: String) -> Bool {
        return vlcOnlyExtensions.contains((name as NSString).pathExtension.lowercased())
    }
}

enum ImageLoader {
    /// Loads and downsamples an image for display. Safe to call from a background queue.
    static func load(item: MediaItem, maxDimension: CGFloat) -> UIImage? {
        var data: Data?
        if let url = item.localURL {
            data = try? Data(contentsOf: url)
        } else if let url = item.remoteURL {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "smb" || scheme == "ftp" {
                // SMB / FTP 不能走 URLSession，改由协议客户端下载到本地缓存
                data = RemoteEntrySupport.loadData(from: url)
            } else {
                var request = URLRequest(url: url)
                for (key, value) in item.headers {
                    request.setValue(value, forHTTPHeaderField: key)
                }
                let semaphore = DispatchSemaphore(value: 0)
                var fetched: Data?
                WebDAVClient.session.dataTask(with: request) { body, _, _ in
                    fetched = body
                    semaphore.signal()
                }.resume()
                semaphore.wait()
                data = fetched
            }
        }
        guard let imageData = data else { return nil }
        return downsample(imageData: imageData, maxDimension: max(64, maxDimension))
    }

    /// 直接按文件 URL 生成缩略图（不把整张原图读入内存，列表预览更快、更省内存）
    static func loadThumbnail(localURL: URL, maxDimension: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(localURL as CFURL, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(64, maxDimension))
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return nil
    }

    private static func downsample(imageData: Data, maxDimension: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(imageData as CFData, sourceOptions) else {
            return UIImage(data: imageData)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension)
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: imageData)
    }
}
