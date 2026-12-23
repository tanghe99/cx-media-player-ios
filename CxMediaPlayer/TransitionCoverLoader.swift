import Foundation
import UIKit
import AVFoundation

/// 滑屏双 view 过渡用的「第二画面封面」。
///
/// 图片直接解码原图；视频无法预解码成一帧 UIImage 交给另一个播放器容器，
/// 因此用视频首帧缩略图作为第二画面参与交叉渐变：手势期间永远有东西可以淡入，
/// 松手提交后封面继续盖住播放器，等真正解码出帧再淡出，避免中间出现黑屏/转圈。
///
/// 分两级：cachedCover 是同步快路径（只读本地/磁盘缓存，不发起网络请求），
/// load 是后台完整加载（网络抽帧 → VLC 快照兜底，带超时保护）。
enum TransitionCoverLoader {

    /// 同步快路径：只读本地/磁盘缓存，绝不解码视频、绝不发起网络请求，
    /// 因此可以安全地在手势 .changed（主线程）里调用而不掉帧
    static func cachedCover(for item: MediaItem, maxDimension: CGFloat) -> UIImage? {
        switch item.kind {
        case .image:
            guard let local = item.localURL else { return nil }
            return ImageLoader.loadThumbnail(localURL: local, maxDimension: maxDimension)
        case .video:
            guard item.localURL == nil, let remote = item.remoteURL else { return nil }
            return VLCThumbnailGenerator.shared.cachedThumbnail(remoteURL: remote)
        }
    }

    /// 后台线程调用：返回可用的过渡封面，拿不到返回 nil（调用方回退到原有位移动画）
    static func load(item: MediaItem, maxDimension: CGFloat) -> UIImage? {
        if item.kind == .image {
            return ImageLoader.load(item: item, maxDimension: maxDimension)
        }
        if let local = item.localURL {
            // 本地视频抽首帧可能耗时，必须留在后台线程
            return firstFrame(asset: AVURLAsset(url: local), maxDimension: maxDimension)
        }
        if let cached = cachedCover(for: item, maxDimension: maxDimension) { return cached }
        guard let remote = item.remoteURL,
              let scheme = remote.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        // MP4/MOV 等 AVFoundation 可解析的容器：借边下边播的 ResourceLoader 抽首帧，速度最快
        if !MediaTypes.requiresVLC(forName: item.name),
           let (asset, loader) = WebDAVResourceLoader.makeAsset(remoteURL: remote, headers: item.headers) {
            let image = firstFrame(asset: asset, maxDimension: maxDimension)
            loader.cancelAll()
            if image != nil { return image }
        }
        // 4K WebM/VP9/AV1 等：VLC 静音短播放抓快照。内部自带 6+9 秒超时与磁盘缓存，
        // 这里再限一次等待，避免手势已经结束很久才回调一张无用的封面
        var result: UIImage?
        let done = DispatchSemaphore(value: 0)
        VLCThumbnailGenerator.shared.thumbnail(remoteURL: remote,
                                               headers: item.headers,
                                               maxDimension: maxDimension) { image in
            result = image
            done.signal()
        }
        _ = done.wait(timeout: .now() + 6)
        return result
    }

    private static func firstFrame(asset: AVURLAsset, maxDimension: CGFloat) -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        if let cg = try? generator.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600),
                                               actualTime: nil) {
            return UIImage(cgImage: cg)
        }
        if let cg = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cg)
        }
        return nil
    }
}
