import Foundation
import UIKit
import QuartzCore

/// 设备能力画像：针对 iPhone Air（A19 Pro / 2736×1260 / ProMotion 120Hz / 灵动岛）
/// 按实际硬件能力分级，而不是硬编码机型名，后续新机型也能自动吃到对应档位。
enum DeviceProfile {

    /// 屏幕原生像素尺寸（固定竖屏坐标系）
    static let nativeSize: CGSize = UIScreen.main.nativeBounds.size

    /// 是否为 ProMotion 高刷屏（iPhone Air 最高 120Hz）
    static var isProMotion: Bool {
        if #available(iOS 15.0, *) {
            return UIScreen.main.maximumFramesPerSecond >= 100
        }
        return false
    }

    /// iPhone Air 的 2736×1260 屏幕（允许横竖两种排列）
    static var isIPhoneAirDisplay: Bool {
        let w = nativeSize.width, h = nativeSize.height
        return (w == 1260 && h == 2736) || (w == 2736 && h == 1260)
    }

    /// A19 Pro 档位：大内存 + 多核心，可以放开解码/缩略图并发与缓存
    static var isHighPerformance: Bool {
        let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1024.0 / 1024.0 / 1024.0
        return memoryGB >= 5.5 && ProcessInfo.processInfo.processorCount >= 6
    }

    /// 设备发热降频时降低后台解码/抽帧并发，避免 4K 播放被抢占
    static var isThermallyThrottled: Bool {
        if #available(iOS 11.0, *) {
            let state = ProcessInfo.processInfo.thermalState
            return state == .serious || state == .critical || state == .fair
        }
        return false
    }

    /// 视频缩略图生成并发数（4K 快照用 VLC 解码，开销较大）
    static var thumbnailConcurrency: Int {
        if isThermallyThrottled { return 1 }
        return isHighPerformance ? 3 : 2
    }

    /// 缩略图内存缓存上限（字节）
    static var thumbnailCacheLimit: Int {
        return isHighPerformance ? 96 * 1024 * 1024 : 40 * 1024 * 1024
    }

    /// 本地回环代理对 WebDAV 主机的最大并发连接数
    static var proxyMaxConnections: Int {
        if isThermallyThrottled { return 6 }
        return isHighPerformance ? 12 : 8
    }

    /// 代理转发时单连接允许在途的最大数据块数
    static var proxyMaxInFlight: Int {
        return isHighPerformance ? 8 : 6
    }

    /// 下一条视频预缓冲的头部字节数（容器头 + 前几帧）；不是整段下载
    static var prefetchHeadBytes: Int64 {
        if isThermallyThrottled { return 4 * 1024 * 1024 }
        return isHighPerformance ? 12 * 1024 * 1024 : 8 * 1024 * 1024
    }

    /// 非 faststart 的 MP4 把 moov 放在文件末尾，补取尾部一小段
    static var prefetchTailBytes: Int64 {
        return 1024 * 1024
    }

    /// 预缓冲磁盘总量上限（最多保留 4 条素材）
    static var prefetchCacheLimit: Int64 {
        return isHighPerformance ? 64 * 1024 * 1024 : 32 * 1024 * 1024
    }

    /// libVLC 网络缓存毫秒数：回环代理模式可小一些，直连需要更多抖动余量
    static func vlcNetworkCaching(proxyMode: Bool) -> Int {
        if isHighPerformance { return proxyMode ? 900 : 1400 }
        return proxyMode ? 600 : 1200
    }

    /// 给关键 CAAnimation 提供 120Hz 帧率提示（需 Info.plist 的
    /// CADisableMinimumFrameDurationOnPhone = true 才会在 iPhone 上生效）
    static func tune(_ animation: CAAnimation) {
        if #available(iOS 15.0, *), isProMotion {
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        }
    }

    /// 高刷屏上滑动/缩放动画用更短的时长，视觉上更跟手
    static var interactionAnimationDuration: TimeInterval {
        return isProMotion ? 0.22 : 0.28
    }
}
