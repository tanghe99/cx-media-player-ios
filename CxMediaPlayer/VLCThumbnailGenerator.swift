import Foundation
import UIKit
import ObjectiveC
import MobileVLCKit

/// 4K 视频（WebM / VP9 / AV1 / MKV / AVI 等 AVFoundation 无法抽帧的格式）的缩略图生成。
/// 复用本地回环代理拿到鉴权/自签证书可用的流，用 libVLC 起一个短暂的静音播放并抓首帧快照，
/// 结果降采样后落磁盘缓存，列表滚动时不再重复解码 4K 素材。
final class VLCThumbnailGenerator: NSObject {

    static let shared = VLCThumbnailGenerator()

    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.alphainventor.cxmediaplayer.vlcthumbs"
        q.maxConcurrentOperationCount = max(1, DeviceProfile.thumbnailConcurrency)
        q.qualityOfService = .userInitiated
        return q
    }()
    private let lock = NSLock()
    private var inFlight = Set<String>()
    private let cacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = base.appendingPathComponent("VLCVideoThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 取缩略图。命中磁盘缓存或已有任务时立即返回；回调在主线程。
    func thumbnail(remoteURL: URL, headers: [String: String],
                    maxDimension: CGFloat,
                    completion: @escaping (UIImage?) -> Void) {
        let key = Self.key(for: remoteURL)
        if let cached = cachedImage(key: key) {
            DispatchQueue.main.async { completion(cached) }
            return
        }
        lock.lock()
        if inFlight.contains(key) { lock.unlock(); return }
        inFlight.insert(key)
        lock.unlock()

        let finish: (UIImage?) -> Void = { [weak self] image in
            guard let self = self else { return }
            self.lock.lock(); self.inFlight.remove(key); self.lock.unlock()
            DispatchQueue.main.async { completion(image) }
        }
        queue.addOperation { [weak self] in
            guard let self = self else { finish(nil); return }
            let image = VLCThumbnailGenerator.makeSnapshot(remoteURL: remoteURL,
                                                          headers: headers,
                                                          maxDimension: maxDimension)
            if let image = image { self.store(image: image, key: key) }
            finish(image)
        }
    }

    /// 只读磁盘缓存，不发起任何网络/解码任务。
    /// 滑屏手势需要「立刻有第二画面」，先命中缓存就能同步做出交叉渐变。
    func cachedThumbnail(remoteURL: URL) -> UIImage? {
        return cachedImage(key: Self.key(for: remoteURL))
    }

    /// 删除指定远程文件的缩略图缓存（重命名/删除文件后调用）
    func invalidate(remoteURL: URL) {
        let key = Self.key(for: remoteURL)
        try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(key + ".jpg"))
    }

    func clearCache() {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in files { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Snapshot

    /// 在后台 Operation 线程阻塞等待主线程里的 VLC 解码完成（主线程不被阻塞）
    private static func makeSnapshot(remoteURL: URL, headers: [String: String],
                                     maxDimension: CGFloat) -> UIImage? {
        let proxy = LocalStreamProxy()
        let prepared = DispatchSemaphore(value: 0)
        var localURL: URL?
        proxy.prepare(remoteURL: remoteURL, headers: headers) { url in
            localURL = url
            prepared.signal()
        }
        if prepared.wait(timeout: .now() + 6) != .success { return nil }
        guard let url = localURL else { return nil }

        let done = DispatchSemaphore(value: 0)
        let box = SnapshotBox()
        DispatchQueue.main.async {
            let worker = VLCThumbnailWorker(url: url, maxDimension: maxDimension) { image in
                box.image = image
                done.signal()
            }
            box.worker = worker
            worker.start()
        }
        if done.wait(timeout: .now() + 9) != .success { return nil }
        return box.image
    }

    private final class SnapshotBox: NSObject {
        var image: UIImage?
        var worker: VLCThumbnailWorker?
    }

    // MARK: - Disk cache

    private func cachedImage(key: String) -> UIImage? {
        let url = cacheDirectory.appendingPathComponent(key + ".jpg")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private func store(image: UIImage, key: String) {
        guard let data = image.jpegData(compressionQuality: 0.82) else { return }
        let url = cacheDirectory.appendingPathComponent(key + ".jpg")
        try? data.write(to: url, options: .atomic)
    }

    private static func key(for url: URL) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }
}

/// 一次短播放 + 快照：全部在主线程操作 VLCMediaPlayer，避免 libVLC 跨线程调用问题。
private final class VLCThumbnailWorker: NSObject, VLCMediaPlayerDelegate {

    private let player: VLCMediaPlayer
    private let media: VLCMedia
    private let drawable: UIView
    private let maxDimension: CGFloat
    private let completion: (UIImage?) -> Void
    private var finished = false
    private var snapshotRequested = false
    private let snapshotPath: URL

    init(url: URL, maxDimension: CGFloat, completion: @escaping (UIImage?) -> Void) {
        drawable = UIView(frame: CGRect(x: 0, y: 0, width: 480, height: 270))
        drawable.backgroundColor = .black
        player = VLCMediaPlayer(options: [])
        media = VLCMedia(url: url)
        self.maxDimension = maxDimension
        self.completion = completion
        snapshotPath = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cxthumb-\(UUID().uuidString).png")
        super.init()
        // 静音、无字幕、极小缓存：只为拿到第一帧画面
        media.addOption(":no-audio")
        media.addOption(":no-spu")
        media.addOption(":no-video-title-show")
        media.addOption(":network-caching=250")
        media.addOption(":file-caching=150")
        media.addOption(":avcodec-hw=any")
        media.addOption(":avcodec-threads=0")
        player.delegate = self
        player.drawable = drawable
        player.media = media
    }

    func start() {
        player.play()
        // 硬性超时：4K 首帧迟迟不出就放弃，避免拖住缩略图队列
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.finish(nil)
        }
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        if player.state == .playing || player.hasVideoOut { requestSnapshot() }
        if player.state == .error { finish(nil) }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        if player.hasVideoOut || (player.time.value?.doubleValue ?? 0) > 100 { requestSnapshot() }
    }

    /// VLC 快照完成回调（VLCMediaPlayerDelegate 可选方法）
    func mediaPlayerSnapshot(_ aNotification: Notification) {
        let image = player.lastSnapshot ?? UIImage(contentsOfFile: snapshotPath.path)
        finish(image)
    }

    private func requestSnapshot() {
        guard !snapshotRequested, !finished else { return }
        snapshotRequested = true
        // 稍等一帧，确保 vout 已经渲染出内容
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, !self.finished else { return }
            let target = self.snapshotPath.path
            guard self.takeSnapshot(path: target) else { self.finish(nil); return }
            // 部分版本不触发 mediaPlayerSnapshot delegate 回调，兜底再轮询一次
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self, !self.finished else { return }
                self.finish(self.player.lastSnapshot ?? UIImage(contentsOfFile: target))
            }
        }
    }

    /// 直接取 IMP 调用 -saveVideoSnapshotAt:withWidth:andHeight:，
    /// 不依赖 Swift 对 Objective-C selector 的导入名（不同 Xcode 版本会被拆成不同名字）。
    private func takeSnapshot(path: String) -> Bool {
        let selector = NSSelectorFromString("saveVideoSnapshotAt:withWidth:andHeight:")
        typealias SnapshotIMP = @convention(c) (AnyObject, Selector, NSString, Int32, Int32) -> Void
        guard let imp = class_getMethodImplementation(type(of: player), selector) else { return false }
        let call = unsafeBitCast(imp, to: SnapshotIMP.self)
        call(player, selector, path as NSString, Int32(maxDimension), 0)
        return true
    }

    private func finish(_ image: UIImage?) {
        guard !finished else { return }
        finished = true
        player.delegate = nil
        player.stop()
        player.drawable = nil
        try? FileManager.default.removeItem(at: snapshotPath)
        completion(VLCThumbnailGenerator.resize(image, maxDimension: maxDimension))
    }
}

extension VLCThumbnailGenerator {
    /// 等比缩小快照，避免 4K 原尺寸图片长期占用内存
    fileprivate static func resize(_ image: UIImage?, maxDimension: CGFloat) -> UIImage? {
        guard let image = image else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let ratio = min(1, maxDimension / max(size.width, size.height))
        if ratio >= 1 { return image }
        let target = CGSize(width: max(1, (size.width * ratio).rounded()),
                            height: max(1, (size.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
