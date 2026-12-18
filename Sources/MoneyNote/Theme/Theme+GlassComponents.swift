import SwiftUI

// MARK: - 液态玻璃交互组件（iOS 26 Liquid Glass 风格）
// 统一质感：所有浮层/按钮基底用原生 glassEffect（无额外实色填充），低版本回退 ultraThinMaterial。
// 注意：不使用泛型 Shape + glassEffect（会触发编译器诊断 bug），改为具体形状封装。

// MARK: - 具体形状玻璃容器
/// 圆形玻璃背景。
struct GlassCircle: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var tint: Color? = nil
    var interactive: Bool = false

    var body: some View {
        if reduceTransparency {
            ZStack {
                Circle().fill(Color(.secondarySystemGroupedBackground))
                if let tint {
                    Circle().fill(tint.opacity(0.14))
                }
            }
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            let c = Circle()
            if let tint {
                c.fill(tint.opacity(0.18))
                    .glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: Circle())
            } else {
                c.fill(.clear)
                    .glassEffect(interactive ? .regular.interactive() : .regular, in: Circle())
            }
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}

/// 胶囊玻璃背景。
struct GlassCapsuleShape: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var tint: Color? = nil
    var interactive: Bool = false

    var body: some View {
        let capsule = Capsule(style: .continuous)
        return Group {
            if reduceTransparency {
                ZStack {
                    capsule.fill(Color(.secondarySystemGroupedBackground))
                    if let tint {
                        capsule.fill(tint.opacity(0.14))
                    }
                }
                .overlay(capsule.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            } else if #available(iOS 26.0, *) {
                if let tint {
                    capsule.fill(tint.opacity(0.18))
                        .glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: capsule)
                } else {
                    capsule.fill(.clear)
                        .glassEffect(interactive ? .regular.interactive() : .regular, in: capsule)
                }
            } else {
                capsule
                    .fill(.ultraThinMaterial)
                    .overlay(capsule.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            }
        }
    }
}

/// 圆角矩形玻璃背景。
struct GlassRoundedRect: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var radius: CGFloat = 20
    var tint: Color? = nil
    var interactive: Bool = false

    var body: some View {
        let rect = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return Group {
            if reduceTransparency {
                ZStack {
                    rect.fill(Color(.secondarySystemGroupedBackground))
                    if let tint {
                        rect.fill(tint.opacity(0.14))
                    }
                }
                .overlay(rect.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            } else if #available(iOS 26.0, *) {
                if let tint {
                    rect.fill(tint.opacity(0.18))
                        .glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: rect)
                } else {
                    rect.fill(.clear)
                        .glassEffect(interactive ? .regular.interactive() : .regular, in: rect)
                }
            } else {
                rect
                    .fill(.ultraThinMaterial)
                    .overlay(rect.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            }
        }
    }
}

// MARK: - 玻璃圆形按钮（无底色原生玻璃）
struct GlassCircleButton: View {
    let systemImage: String
    var tint: Color? = nil
    var size: CGFloat = 44
    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint ?? .primary)
                .frame(width: size, height: size)
                .background(GlassCircle(tint: tint, interactive: true))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - 玻璃胶囊按钮（无底色原生玻璃）
struct GlassCapsule<Content: View>: View {
    var tint: Color? = nil
    var minHeight: CGFloat = 50
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(GlassCapsuleShape(tint: tint))
            .clipShape(Capsule(style: .continuous))
    }
}

// MARK: - 玻璃菜单（系统原生 Menu + 玻璃胶囊 label）
/// `showsBackground: false` 用于「已在系统工具栏/自带玻璃容器内」的场景，
/// 避免玻璃背景与系统工具栏玻璃叠加成双层玻璃。
struct GlassMenuButton<Content: View>: View {
    let items: [GlassMenuItem]
    var showsBackground: Bool = true
    @ViewBuilder var label: Content

    var body: some View {
        Menu {
            ForEach(items) { item in
                Button {
                    item.action()
                } label: {
                    if item.isSelected {
                        SwiftUI.Label(item.title, systemImage: "checkmark")
                    } else if let icon = item.systemImage {
                        SwiftUI.Label(item.title, systemImage: icon)
                    } else {
                        Text(item.title)
                    }
                }
            }
        } label: {
            label
                .padding(.horizontal, showsBackground ? 14 : 4)
                .padding(.vertical, 8)
                .background {
                    if showsBackground { GlassCapsuleShape(interactive: true) }
                }
                .clipShape(Capsule(style: .continuous))
                .fixedSize()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuOrder(.fixed)
    }
}

/// 玻璃菜单项。
struct GlassMenuItem: Identifiable {
    let id = UUID()
    let title: String
    let systemImage: String?
    var isSelected: Bool = false
    let action: () -> Void
}

// MARK: - 玻璃分段控件
struct GlassSegmented<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let title: (T) -> String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = option }
                } label: {
                    Text(title(option))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(selected ? .white : .secondary)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background {
                            if selected {
                                Capsule(style: .continuous).fill(Theme.accent)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(GlassCapsuleShape())
        .clipShape(Capsule(style: .continuous))
    }
}
