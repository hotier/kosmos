import SwiftUI

// MARK: - 设计系统（配色 / 圆角 / 字号 / 液态玻璃）
// 遵循 iOS HIG + iOS 26 Liquid Glass：玻璃用于"功能层"（浮层/导航/按钮），
// 内容卡片用系统分组背景色，避免全场玻璃导致的视觉噪音。
enum Theme {
    // MARK: 品牌色（蓝白配色，明暗自适应）
    static let accent = Color(light: 0x2F6BFF, dark: 0x6E9BFF)        // 主色：品牌蓝
    static let accentDeep = Color(light: 0x1F4FD8, dark: 0x4C7BFF)
    static let income = Color(light: 0x1F9D55, dark: 0x4FD98A)        // 收入：绿
    static let expense = Color(light: 0x2F6BFF, dark: 0x6E9BFF)      // 支出：蓝
    static let transfer = Color(light: 0x7B61C9, dark: 0xA48BFF)     // 转账：紫

    /// 页面背景（浅蓝白渐变，衬托玻璃）
    static var pageBackground: LinearGradient {
        LinearGradient(
            colors: [Color(light: 0xEAF1FF, dark: 0x0E1420), Color(light: 0xF7FAFF, dark: 0x121A28)],
            startPoint: .top, endPoint: .bottom
        )
    }

    static func color(for type: TxType) -> Color {
        switch type {
        case .expense: return expense
        case .income: return income
        case .transfer: return transfer
        }
    }

    static func amountColor(for type: TxType) -> Color {
        switch type {
        case .expense: return .primary
        case .income: return income
        case .transfer: return .secondary
        }
    }

    // MARK: 分类图标彩色循环（明暗自适应）
    private static let palette: [(light: UInt, dark: UInt)] = [
        (0x3478F6, 0x6E9BFF), (0xF5A623, 0xFFB84D), (0xE8543F, 0xFF7A66),
        (0x2FA84F, 0x5FCB7C), (0x9B59B6, 0xC08DE0), (0x16A2B8, 0x4FCEDF),
        (0xFF7A59, 0xFF9C82), (0x5B8DEF, 0x8EB3FF),
    ]

    static func categoryColor(_ id: String) -> Color {
        var hash = 0
        for scalar in id.unicodeScalars { hash = (hash &* 31 &+ Int(scalar.value)) & 0x7fffffff }
        let pair = palette[hash % palette.count]
        return Color(light: pair.light, dark: pair.dark)
    }

    // MARK: 间距（8pt 栅格）
    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 16
        static let l: CGFloat = 24
        static let xl: CGFloat = 32
    }

    // MARK: 圆角
    enum Radius {
        static let card: CGFloat = 20
        static let chip: CGFloat = 12
        static let pill: CGFloat = 999
    }
}

// MARK: - 内容卡片（系统分组背景，非玻璃）
struct ContentCard<Content: View>: View {
    var radius: CGFloat = Theme.Radius.card
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: - 玻璃卡片（浮层 / 强调区块用）
// iOS 26+ 用原生 glassEffect；低版本回退 ultraThinMaterial。
struct GlassCard<Content: View>: View {
    var radius: CGFloat = Theme.Radius.card
    var tint: Color? = nil
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity)
            .background(glassBackground)
            .clipShape(shape)
    }

    @ViewBuilder private var glassBackground: some View {
        if #available(iOS 26.0, *) {
            if let tint {
                shape
                    .fill(.clear)
                    .glassEffect(.regular.tint(tint), in: shape)
            } else {
                shape
                    .fill(.clear)
                    .glassEffect(.regular, in: shape)
            }
        } else {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
        }
    }
}

// MARK: - 格式化
enum Money {
    static func format(_ cents: Int) -> String {
        String(format: "%.2f", Double(cents) / 100)
    }

    static func display(_ cents: Int) -> String {
        let yuan = abs(cents) / 100
        let frac = abs(cents) % 100
        return "\(yuan).\(frac < 10 ? "0" : "")\(frac)"
    }

    static func grouped(_ cents: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: Double(abs(cents)) / 100)) ?? display(cents)
    }
}

// MARK: - 自适应双色
extension Color {
    init(light: UInt, dark: UInt) {
        self.init(UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light)
        })
    }
}

extension UIColor {
    convenience init(rgb: UInt) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }
}

// MARK: - 月份格式
enum MonthFormatter {
    static func display(_ month: String) -> String {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let m = Int(parts[1]) else { return month }
        return "\(parts[0])年\(m)月"
    }
}
