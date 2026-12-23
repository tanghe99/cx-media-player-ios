import Foundation
import UIKit
import MobileVLCKit

/// VLC 解码后端：处理 iOS 原生 AVFoundation 不支持的容器 / 编码
/// （WebM、VP9/AV1 4K、MKV、AVI、HEVC 10-bit 等）。
/// libVLC 直接向 WebDAV 服务器发起 Range 请求，4K 大文件边下边播，无需整段下载。
final class VLCPlaybackBackend: NSObject, VLCMediaPlayerDelegate {

    let videoView: UIView
    private let player: VLCMediaPlayer
    private let media: VLCMedia
    private var progressTimer: Timer?
    private var watchdog: Timer?
    private var readyReported = false
    private var failureReported = false
    private var endedReported = false
    private var fillMode = false
    private var fillApplied = false

    var onReady: (() -> Void)?
    var onProgress: ((_ current: Double, _ duration: Double) -> Void)?
    var onPlayingChanged: ((_ playing: Bool) -> Void)?
    var onEnded: (() -> Void)?
    var onFailure: ((_ message: String) -> Void)?

    var isPlaying: Bool { player.isPlaying }
    var hasEnded: Bool { endedReported }

    var rate: Float {
        get { player.rate }
        set { player.rate = max(0.25, min(4.0, newValue)) }
    }

    var volume: Float {
        get { Float(player.audio?.volume ?? 100) / 100.0 }
        set { player.audio?.volume = Int32(max(0, min(2, newValue)) * 100) }
    }

    var currentSeconds: Double {
        (player.time?.value?.doubleValue ?? 0) / 1000.0
    }

    var durationSeconds: Double {
        let length = (media.length?.value?.doubleValue ?? 0) / 1000.0
        if length > 0 { return length }
        let remaining = (player.remainingTime?.value?.doubleValue ?? 0) / 1000.0
        return max(0, currentSeconds + remaining)
    }

    init(url: URL, headers: [String: String]) {
        videoView = UIView()
        videoView.backgroundColor = .black
        videoView.isUserInteractionEnabled = false
        player = VLCMediaPlayer(options: [])
        media = VLCMedia(url: Self.authenticatedURL(url, headers: headers))
        super.init()
        player.delegate = self
        player.drawable = videoView
        // 4K 高码率需要更充足的网络缓冲；同时允许自签证书、断线重连与硬件解码
        media.addOption(":network-caching=3000")
        media.addOption(":file-caching=3000")
        media.addOption(":clock-jitter=0")
        media.addOption(":clock-synchro=0")
        media.addOption(":http-reconnect")
        media.addOption(":no-tls-verify")
        media.addOption(":avcodec-hw=any")
        player.media = media
    }

    /// 把 WebDAV 的 Basic 鉴权信息写进 URL（libVLC 的 HTTP access 从 URL 凭证读取账号密码）
    private static func authenticatedURL(_ url: URL, headers: [String: String]) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let auth = headers["Authorization"],
              auth.lowercased().hasPrefix("basic ") else { return url }
        let token = String(auth.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: token),
              let text = String(data: data, encoding: .utf8),
              let colon = text.range(of: ":") else { return url }
        comps.user = String(text[..<colon.lowerBound])
        comps.password = String(text[colon.upperBound...])
        return comps.url ?? url
    }

    func play() {
        endedReported = false
        player.play()
        startProgressTimer()
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            guard let self = self, !self.readyReported else { return }
            self.reportFailure("解码器打开超时，请确认服务器地址、账号与视频格式")
        }
    }

    func pause() {
        player.pause()
    }

    func replay() {
        endedReported = false
        player.stop()
        player.media = media
        player.position = 0
        player.play()
    }

    func seek(by delta: Double) {
        let total = durationSeconds
        let target = max(0, currentSeconds + delta)
        if total > 0 {
            player.position = Float(min(target / total, 0.999))
        } else {
            player.jumpForward(Int32(max(0, delta)))
        }
    }

    func seek(toFraction fraction: Double) {
        guard player.isSeekable else { return }
        player.position = Float(max(0, min(0.999, fraction)))
    }

    /// 按比例裁切铺满画面（VLC 输出默认等比适配，这里用变换实现填充）
    func setFill(_ fill: Bool) {
        fillMode = fill
        applyFill()
    }

    func layout() {
        applyFill()
    }

    private func applyFill() {
        if fillApplied {
            videoView.transform = .identity
            fillApplied = false
        }
        guard fillMode else { return }
        let size = player.videoSize
        let bounds = videoView.bounds
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        let fill = max(bounds.width / size.width, bounds.height / size.height)
        let scale = min(4, fill / max(fit, 0.0001))
        videoView.transform = CGAffineTransform(scaleX: scale, y: scale)
        fillApplied = true
    }

    func stop() {
        progressTimer?.invalidate()
        progressTimer = nil
        watchdog?.invalidate()
        watchdog = nil
        player.delegate = nil
        player.stop()
        player.drawable = nil
        videoView.transform = .identity
    }

    private func startProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.player.hasVideoOut && !self.readyReported {
                self.markReady()
            }
            self.onProgress?(self.currentSeconds, self.durationSeconds)
        }
    }

    private func markReady() {
        guard !readyReported else { return }
        readyReported = true
        watchdog?.invalidate()
        watchdog = nil
        DispatchQueue.main.async { [weak self] in
            self?.onReady?()
        }
    }

    private func reportFailure(_ message: String) {
        guard !failureReported else { return }
        failureReported = true
        progressTimer?.invalidate()
        watchdog?.invalidate()
        DispatchQueue.main.async { [weak self] in
            self?.onFailure?(message)
        }
    }

    // MARK: - VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            switch self.player.state {
            case .playing:
                self.markReady()
                self.onPlayingChanged?(true)
            case .paused, .stopped:
                self.onPlayingChanged?(false)
            case .ended:
                guard !self.endedReported else { return }
                self.endedReported = true
                self.onPlayingChanged?(false)
                self.onEnded?()
            case .error:
                self.reportFailure("VLC 解码器无法打开该视频（格式、编码或网络鉴权问题）")
            default:
                break
            }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onProgress?(self.currentSeconds, self.durationSeconds)
        }
    }
}
