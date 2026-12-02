import SwiftUI
import AppKit

/// 设计系统 Tokens：现代原生 macOS 质感，深浅色自适应，克制光影与微信绿品牌色。
enum DesignTokens {
    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 18
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let card: CGFloat = 14
        static let control: CGFloat = 10
        static let badge: CGFloat = 9
        static let pill: CGFloat = 999
    }

    enum Colors {
        static let background = Color.dynamic(light: 0xF5F6F8, dark: 0x161719)
        static let surface = Color.dynamic(light: 0xFFFFFF, dark: 0x202226)
        static let surfaceElevated = Color.dynamic(light: 0xFFFFFF, dark: 0x26292E)
        static let surfaceSubtle = Color.dynamic(light: 0xF1F3F5, dark: 0x191B1E)
        static let border = Color.dynamic(light: 0xE5E8EC, dark: 0x31353C)
        static let borderHover = Color.dynamic(light: 0xCDD4DC, dark: 0x454B55)
        static let separator = Color(nsColor: .separatorColor).opacity(0.6)
        /// 微信绿主色与渐变深色
        static let accent = Color.dynamic(light: 0x07C160, dark: 0x1FD172)
        static let accentDeep = Color.dynamic(light: 0x05A551, dark: 0x14B45E)
        static let warning = Color.dynamic(light: 0xE67E22, dark: 0xF59E0B)
        static let danger = Color.dynamic(light: 0xE03E3E, dark: 0xF87171)
        static let info = Color.dynamic(light: 0x2563EB, dark: 0x60A5FA)
        static let cardShadow = Color.dynamic(light: 0x0F172A, dark: 0x000000)
    }

    /// 状态色调 → 颜色（配合 SF Symbol + 文案三重表达）。
    static func toneColor(_ tone: StatusTone) -> Color {
        switch tone {
        case .neutral: return .secondary
        case .info: return Colors.info
        case .success: return Colors.accent
        case .warning: return Colors.warning
        case .danger: return Colors.danger
        }
    }

    /// 现代原生卡片容器：continuous 圆角 + 细描边 + 轻盈漫反射阴影，可选悬停高亮。
    struct Card: ViewModifier {
        var padding: CGFloat = Spacing.md
        var hovered: Bool = false

        func body(content: Content) -> some View {
            content
                .padding(padding)
                .background(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .fill(hovered ? Colors.surfaceElevated : Colors.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .stroke(hovered ? Colors.borderHover : Colors.border, lineWidth: 1)
                )
                .shadow(color: Colors.cardShadow.opacity(hovered ? 0.08 : 0.04), radius: hovered ? 12 : 8, x: 0, y: 2)
        }
    }
}

/// 精致的圆角图标底托（32×32 / 36×36 / 40×40 通用）。
struct IconBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 34
    var iconFont: Font = .system(size: 15, weight: .semibold)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.12))
            Image(systemName: symbol)
                .font(iconFont)
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

/// 状态胶囊标签（如 APFS / 已外置 / 官网下载版）。
struct StatusPill: View {
    let text: String
    let tone: StatusTone
    var symbol: String? = nil

    private var tint: Color { DesignTokens.toneColor(tone) }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tone == .neutral ? .secondary : tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(tint.opacity(tone == .neutral ? 0.10 : 0.13))
        )
    }
}

/// 微信绿主操作按钮样式（微妙渐变 + 柔和投影 + 悬停/按压微动效）。
struct ProminentWeChatButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 26)
            .frame(minWidth: 230, minHeight: 42)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        isEnabled
                        ? LinearGradient(
                            colors: [DesignTokens.Colors.accent, DesignTokens.Colors.accentDeep],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        : LinearGradient(
                            colors: [Color.secondary.opacity(0.32), Color.secondary.opacity(0.28)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(.white.opacity(isEnabled ? 0.18 : 0), lineWidth: 1)
            )
            .shadow(
                color: isEnabled
                    ? DesignTokens.Colors.accent.opacity(isHovered ? 0.34 : 0.22)
                    : .clear,
                radius: isHovered ? 12 : 8,
                x: 0,
                y: isHovered ? 4 : 3
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.94 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.15), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

extension View {
    func cardStyle(padding: CGFloat = DesignTokens.Spacing.md, hovered: Bool = false) -> some View {
        modifier(DesignTokens.Card(padding: padding, hovered: hovered))
    }
}

extension Color {
    /// 深浅色双值动态颜色。
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
