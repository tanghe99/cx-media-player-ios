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
    private var playingIntent = true
    private var lastReportedPlaying: Bool?
    /// 4K 高帧率下 libVLC 的 timeChanged 回调很密，节流进度刷新避免主线程被 UI 更新拖慢
    private var lastProgressReport: TimeInterval = 0

    var onReady: (() -> Void)?
    /// 首帧已真正有视频输出：播放页据此撤销过渡封面，避免提前露出黑底
    var onFirstFrame: (() -> Void)?
    var onProgress: ((_ current: Double, _ duration: Double) -> Void)?
    var onPlayingChanged: ((_ playing: Bool) -> Void)?
    var onEnded: (() -> Void)?
    var onFailure: ((_ message: String) -> Void)?
    /// 失败判定前的等待时长；直连重试阶段设短一些，减少用户对着转圈的时间
    var watchdogSeconds: TimeInterval = 10

    /// 用「用户播放意图」而非 libVLC 瞬时状态判断：4K 边下边播时状态会在
    /// Buffering/Playing 之间频繁抖动，直接用 player.isPlaying 会让菜单计时与播放按钮失灵
    var isPlaying: Bool { playingIntent && !endedReported && !failureReported }
    var hasEnded: Bool { endedReported }
    var isReady: Bool { readyReported }

    var rate: Float {
        get { player.rate }
        set { player.rate = max(0.25, min(4.0, newValue)) }
    }

    var volume: Float {
        get { Float(player.audio?.volume ?? 100) / 100.0 }
        set { player.audio?.volume = Int32(max(0, min(2, newValue)) * 100) }
    }

    var currentSeconds: Double {
        (player.time.value?.doubleValue ?? 0) / 1000.0
    }

    var durationSeconds: Double {
        let length = (media.length.value?.doubleValue ?? 0) / 1000.0
        if length > 0 { return length }
        let remaining = (player.remainingTime?.value?.doubleValue ?? 0) / 1000.0
        return max(0, currentSeconds + remaining)
    }

    init(url: URL, headers: [String: String], proxyMode: Bool = false) {
        videoView = UIView()
        videoView.backgroundColor = .black
        videoView.isUserInteractionEnabled = false
        player = VLCMediaPlayer(options: [])
        media = VLCMedia(url: Self.authenticatedURL(url, headers: headers))
        super.init()
        player.delegate = self
        player.drawable = videoView
        // 本地回环代理已负责转发与预读，libVLC 只需较小的解码缓冲即可出首帧；
        // iPhone Air（A19 Pro / 120Hz）适当加大到 900ms 换取 4K 连续播放不抖动
        media.addOption(":network-caching=\(DeviceProfile.vlcNetworkCaching(proxyMode: proxyMode))")
        media.addOption(":file-caching=300")
        media.addOption(":http-reconnect")
        media.addOption(":no-tls-verify")
        media.addOption(":avcodec-hw=any")
        media.addOption(":avcodec-threads=0")
        // 减少解码—显示的时钟抖动与排队延迟：4K 高帧率下画面更连贯
        media.addOption(":clock-jitter=0")
        media.addOption(":clock-synchro=0")
        media.addOption(":no-video-title-show")
        media.addOption(":drop-late-frames")
        media.addOption(":skip-frames")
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
        playingIntent = true
        player.play()
        startProgressTimer()
        // 10 秒内若完全没有任何视频输出/时间推进，才判定连接或解码失败并降级；
        // 一旦开始出画就取消看门狗，避免误杀慢速起播的 4K 大文件。
        // 缩短到 10 秒是为了避免失败时用户长时间对着转圈（20 秒 + 直连重试会翻倍）
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: watchdogSeconds, repeats: false) { [weak self] _ in
            guard let self = self, !self.readyReported else { return }
            // 已有视频输出时只是轮询错过，不能误判失败并降级整段下载
            if self.player.hasVideoOut { self.markReady(); return }
            self.reportFailure("解码器打开超时，请确认服务器地址、账号与视频格式")
        }
    }

    func pause() {
        playingIntent = false
        player.pause()
    }

    func replay() {
        endedReported = false
        playingIntent = true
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
        } else if delta >= 0 {
            player.jumpForward(Int32(delta))
        } else {
            player.jumpBackward(Int32(-delta))
        }
    }

    func seek(toFraction fraction: Double) {
        // 不要用 player.isSeekable 做守卫：4K 边下边播处于 Buffering 时该值为 false，
        // 会让进度条拖动毫无反应。position setter 自身会处理未就绪的情况。
        let target = Float(max(0, min(0.999, fraction)))
        guard abs(player.position - target) > 0.0005 else { return }
        player.position = target
        // seek 后强制刷新一次进度，避免等计时器才显示新位置
        reportProgress(force: true)
    }

    private func reportProgress(force: Bool = false) {
        let now = Date.timeIntervalSinceReferenceDate
        guard force || now - lastProgressReport >= 0.2 else { return }
        lastProgressReport = now
        onProgress?(currentSeconds, durationSeconds)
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
        // 0.15 秒轮询首帧（进度文本仍由 reportProgress 按 0.2 秒节流），
        // 让封面在真正出画后尽快淡出，缩短上下滑后的「停一下」观感
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // hasVideoOut 才代表视频输出已建立；只用状态 .playing 或时间推进
            // 判就绪会早于实际出画，让封面提前淡出而闪黑
            if self.player.hasVideoOut && !self.readyReported {
                self.markReady()
            }
            self.reportProgress()
        }
    }

    private func markReady() {
        guard !readyReported else { return }
        readyReported = true
        watchdog?.invalidate()
        watchdog = nil
        DispatchQueue.main.async { [weak self] in
            self?.onReady?()
            self?.onFirstFrame?()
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
                // 不在这里 markReady：libVLC 报 .playing 时首帧往往还没渲染，
                // 交给 startProgressTimer 的 hasVideoOut 轮询来判定
                self.notifyPlaying(true)
            case .paused:
                self.notifyPlaying(false)
            case .ended:
                guard !self.endedReported else { return }
                self.endedReported = true
                self.playingIntent = false
                self.notifyPlaying(false)
                self.onEnded?()
            case .error:
                self.reportFailure("VLC 解码器无法打开该视频（格式、编码或网络鉴权问题）")
            default:
                // Buffering / Opening / Stopped 不改播放意图，避免状态抖动打断菜单计时
                break
            }
        }
    }

    private func notifyPlaying(_ playing: Bool) {
        guard lastReportedPlaying != playing else { return }
        lastReportedPlaying = playing
        onPlayingChanged?(playing)
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // 与 progressTimer 保持同一判据：只有真正有视频输出才算首帧
            if self.player.hasVideoOut && !self.readyReported {
                self.markReady()
            }
            self.reportProgress()
        }
    }
}
