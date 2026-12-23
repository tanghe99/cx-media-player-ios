import UIKit

/// 系统文件 / 相册选择器的统一呈现样式。
///
/// 系统选择器默认以卡片窗口（pageSheet / formSheet）弹出，字体与图标还会跟随系统「文字大小」放大，
/// 与 App 内固定字号的列表观感不一致。这里统一处理：
/// - 全屏呈现（iPhone / iPad 一致）；
/// - 呈现后把内部字体温和缩到 App 规范（标题 ≤16pt、辅助文字 ≤12pt），并关闭动态字体放大；
/// - 正方形小图标等比缩到 0.8（只改 transform、不动约束，系统重载列表也不会破坏布局）。
///
/// 系统选择器视图层级属于私有实现，遍历未必覆盖全部 cell；以下操作全部使用公开 API，
/// 且失败时保持系统原样，不影响选择功能。
enum SystemPickerStyle {

    static func present(_ picker: UIViewController, from host: UIViewController) {
        picker.modalPresentationStyle = .fullScreen
        host.present(picker, animated: true) { [weak picker] in
            guard let picker = picker else { return }
            compact(picker.view)
            // 目录内容是异步加载的，加载完成后会重建列表视图，补两次覆盖
            for delay in [0.35, 0.9] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak picker] in
                    guard let picker = picker else { return }
                    compact(picker.view)
                }
            }
        }
    }

    private static func compact(_ root: UIView?) {
        guard let root = root else { return }
        func walk(_ view: UIView) {
            if let label = view as? UILabel {
                let size = label.font?.pointSize ?? 0
                if size >= 15, let font = label.font {
                    label.font = font.withSize(min(size, 16))
                } else if size > 0, let font = label.font {
                    label.font = font.withSize(min(size, 12))
                }
                label.adjustsFontForContentSizeCategory = false
            } else if let icon = view as? UIImageView, icon.image != nil,
                      icon.bounds.width >= 18, icon.bounds.width <= 56,
                      abs(icon.bounds.width - icon.bounds.height) < 6,
                      icon.transform == .identity {
                icon.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
    }
}
