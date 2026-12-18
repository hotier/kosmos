import SwiftUI

// MARK: - 侧边抽屉
/// 侧边栏内容（铺满一屏、可滚动）：
/// 头像昵称 → 月历卡 → 「更多功能」三列宫格 → 「快捷记账」三列宫格 → 底部列表行（设置 / AI助手）。
struct SidebarView: View {
    let onNavigate: (SidebarDestination) -> Void
    let onOpenAssistant: () -> Void
    let onClose: () -> Void
    @AccessibilityFocusState private var closeButtonFocused: Bool

    private let moreFeatures: [SidebarDestination] = [
        .stats, .assets, .books, .budget, .savings, .widget, .categories,
    ]

    private let quickActions: [SidebarDestination] = [
        .scan, .importExport, .autoRecord, .scheduled,
    ]

    private let gridColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: Theme.Spacing.s),
        count: 3
    )

    var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    profileHeader
                    CalendarCard()
                    section(title: "更多功能", items: moreFeatures)
                    section(title: "快捷记账", items: quickActions)
                    bottomRows
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.xl)
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityAction(.escape) {
            onClose()
        }
        .onAppear {
            Task { @MainActor in
                await Task.yield()
                closeButtonFocused = true
            }
        }
    }

    // MARK: 背景
    private var background: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()
            RadialGradient(
                colors: [Theme.accent.opacity(0.22), Theme.accent.opacity(0.0)],
                center: .topLeading,
                startRadius: 0,
                endRadius: 360
            )
            .ignoresSafeArea()
        }
    }

    // MARK: 顶部头像 + 昵称
    private var profileHeader: some View {
        HStack(spacing: Theme.Spacing.m) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.18))
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("记账达人")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                Text("记录每一笔，攒下小金库")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            closeButton
        }
    }

    private var closeButton: some View {
        GlassCircleButton(systemImage: "xmark", size: 44, label: "关闭侧边栏") {
            onClose()
        }
        .accessibilityFocused($closeButtonFocused)
    }

    // MARK: 分组（更多功能 / 快捷记账）
    private func section(title: String, items: [SidebarDestination]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            ContentCard(radius: Theme.Radius.card, padding: Theme.Spacing.m) {
                LazyVGrid(columns: gridColumns, spacing: Theme.Spacing.m) {
                    ForEach(items) { item in
                        gridButton(item)
                    }
                }
            }
        }
    }

    private func gridButton(_ destination: SidebarDestination) -> some View {
        Button {
            onNavigate(destination)
        } label: {
            VStack(spacing: 8) {
                Image(systemName: destination.symbolName)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
                            .fill(Theme.accent.opacity(0.12))
                    )
                Text(destination.rawValue)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(destination.rawValue)
    }

    // MARK: 底部列表行（设置 / AI助手）
    private var bottomRows: some View {
        VStack(spacing: 0) {
            bottomRow(title: "设置", symbolName: SidebarDestination.settings.symbolName) {
                onNavigate(.settings)
            }
            Divider().padding(.leading, 52)
            bottomRow(title: "AI助手", symbolName: "sparkles") {
                onOpenAssistant()
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    private func bottomRow(
        title: String,
        symbolName: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: symbolName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.Spacing.m)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

#Preview {
    SidebarView(onNavigate: { _ in }, onOpenAssistant: {}, onClose: {})
        .environment(Store())
        .frame(width: 375, height: 812)
}
