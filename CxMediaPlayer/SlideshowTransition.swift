import Foundation

/// 幻灯片图片切换效果
enum SlideshowTransition: Int, CaseIterable {
    case slide = 0           // 左右滑动（原版行为）
    case fade = 1             // 渐变（交叉淡化）
    case fadeThroughBlack = 2 // 黑场淡出淡入
    case zoom = 3             // 缩放淡入
    case flip = 4             // 翻转
    case pushUp = 5           // 上下推入
    case dualFade = 6         // 滑屏渐变（两个 view 交叉过渡）

    var title: String {
        switch self {
        case .slide: return "左右滑动"
        case .fade: return "渐变淡入"
        case .fadeThroughBlack: return "黑场淡出"
        case .zoom: return "缩放淡入"
        case .flip: return "翻转"
        case .pushUp: return "上下推入"
        case .dualFade: return "滑屏渐变（双画面）"
        }
    }

    /// 是否基于画面位移动画（复用 switchTo 的进出场动画）
    var usesStageSlide: Bool {
        return self == .slide || self == .pushUp
    }

    static func fromStored(_ raw: Int?) -> SlideshowTransition {
        guard let raw = raw, let value = SlideshowTransition(rawValue: raw) else { return .slide }
        return value
    }
}
