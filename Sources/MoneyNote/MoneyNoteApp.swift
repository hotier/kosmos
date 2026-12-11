import SwiftUI

@main
struct MoneyNoteApp: App {
    @State private var store = Store()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(Theme.accent)
                .preferredColorScheme(colorScheme(for: store.settings.theme))
                .task {
                    store.seedSampleDataIfNeeded()
                    store.generateDueRecurring(referenceMonth: store.currentMonth())
                    await syncNotifications()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || phase == .inactive {
                Task { await store.flush() }
            } else if phase == .active {
                store.generateDueRecurring(referenceMonth: store.currentMonth())
            }
        }
    }

    private func colorScheme(for theme: AppTheme) -> ColorScheme? {
        switch theme {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private func syncNotifications() async {
        if store.settings.notifications.dailyReminderEnabled {
            await NotificationManager.shared.scheduleDailyReminder(
                hour: store.settings.notifications.dailyReminderHour,
                minute: store.settings.notifications.dailyReminderMinute
            )
        }
    }
}

/// 根视图：主页 + 左滑抽屉侧边栏 + 功能页全屏呈现。
/// 功能页用 fullScreenCover 打开（各页自带 NavigationStack，天然隔离，避免嵌套栈问题）。
struct RootView: View {
    @Environment(Store.self) private var store
    @State private var showSidebar = false
    @State private var activeDestination: SidebarDestination?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let sidebarWidth: CGFloat = 320

    var body: some View {
        ZStack(alignment: .leading) {
            HomeView(onOpenSidebar: { openSidebar() })

            // 抽屉遮罩
            if showSidebar {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture { closeSidebar() }
                    .transition(.opacity)
            }

            // 侧边抽屉
            if showSidebar {
                SidebarView(
                    onNavigate: { destination in
                        handleNavigate(destination)
                    },
                    onClose: { closeSidebar() }
                )
                .frame(width: sidebarWidth)
                .frame(maxHeight: .infinity)
                .background(Color(.systemBackground))
                .transition(.move(edge: .leading))
                .shadow(color: .black.opacity(0.2), radius: 20, x: 8, y: 0)
            }
        }
        // 功能页全屏呈现
        .fullScreenCover(item: $activeDestination) { destination in
            destinationView(destination)
        }
    }

    // MARK: - 抽屉开合
    private func openSidebar() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) { showSidebar = true }
    }

    private func closeSidebar() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) { showSidebar = false }
    }

    private func handleNavigate(_ destination: SidebarDestination) {
        // 先关抽屉，再打开功能页，避免动画叠加
        closeSidebar()
        if reduceMotion {
            activeDestination = destination
        } else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                activeDestination = destination
            }
        }
    }

    // MARK: - 目的地呈现
    // 统一由 RootView 提供唯一 NavigationStack + 返回按钮（放进导航栏 toolbar），
    // 各功能页不再自带 NavigationStack，避免嵌套与返回按钮与标题重合。
    @ViewBuilder
    private func destinationView(_ destination: SidebarDestination) -> some View {
        NavigationStack {
            Group {
                switch destination {
                case .stats: StatsView()
                case .assets: AssetsView()
                case .books: BookListView()
                case .budget: BudgetView()
                case .savings: SavingsGoalsView()
                case .widget: OverviewView()
                case .categories: CategoryManageView()
                case .importExport: DataManageView()
                case .autoRecord: AutoRecordView()
                case .scheduled: RecurringRulesView()
                case .scan: ScanView()
                case .settings: SettingsView()
                case .assistant: AssistantChatView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        activeDestination = nil
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("返回")
                }
            }
        }
    }
}

/// 占位功能页（尚未实现的功能入口）。
struct PlaceholderFeatureView: View {
    let title: String
    let icon: String

    var body: some View {
        ContentUnavailableView(
            title,
            systemImage: icon,
            description: Text("该功能正在开发中，敬请期待。")
        )
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
    }
}
