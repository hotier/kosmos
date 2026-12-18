import Combine
import SwiftUI
import UIKit

@MainActor
final class MoneyNoteAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == ModelDownloadManager.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        ModelDownloadManager.handleBackgroundEvents(
            completionHandler: completionHandler
        )
    }
}

@main
struct MoneyNoteApp: App {
    @UIApplicationDelegateAdaptor(MoneyNoteAppDelegate.self) private var appDelegate
    @State private var store = SharedStore.shared
    @State private var assistantChat = AssistantChatModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(assistantChat)
                .tint(Theme.accent)
                .preferredColorScheme(colorScheme(for: store.settings.theme))
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: UIApplication.didReceiveMemoryWarningNotification
                    )
                ) { _ in
                    LocalModelLifecycle.releaseLoadedModel(reason: "收到系统内存警告")
#if DEBUG
                    DebugBridgeRuntime.shared.noteMemoryWarning()
#endif
                }
                .task {
                    diagLog("App", "启动 · \(DIAG_APP_INFO)", category: .app)
#if DEBUG
                    DebugBridgeRuntime.shared.attach(
                        store: store,
                        assistantChat: assistantChat
                    )
                    DebugBridgeRuntime.shared.updateScenePhase(scenePhase)
#endif
                    store.seedSampleDataIfNeeded()
                    let n = store.generateDueRecurring(referenceMonth: store.currentMonth())
                    if n > 0 { diagLog("App", "生成到期周期记账 \(n) 笔", category: .data) }
                    await syncNotifications()
                }
        }
        .onChange(of: scenePhase) { _, phase in
#if DEBUG
            DebugBridgeRuntime.shared.updateScenePhase(phase)
#endif
            if phase == .background || phase == .inactive {
                diagLog("App", "进入后台/失活，flush 存档", category: .app)
                DiagnosticLog.shared.flushNow()
                Task { await store.flush() }
            } else if phase == .active {
                diagLog("App", "回到前台", category: .app)
                store.reloadFromDiskIfNewer()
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

/// 根视图：主页 + 侧边抽屉 + 原生 NavigationStack 功能页。
struct RootView: View {
    @Environment(Store.self) private var store
    @State private var showSidebar = false
    @State private var navigationPath: [SidebarDestination] = []
    @State private var destinationWriteLocked = false
    @State private var pendingSidebarAction: Task<Void, Never>?
    @State private var showSidebarAssistant = false
    @State private var openManualAfterSidebarAssistant = false
    @State private var showManualAfterSidebarAssistant = false
    @State private var reopenSidebarAssistantAfterManual = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack(path: $navigationPath) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    HomeView(
                        onOpenSidebar: { openSidebar() },
                        onNavigate: { destination in
                            navigateImmediately(to: destination)
                        }
                    )
                    .accessibilityHidden(showSidebar)

                    if showSidebar {
                        Color.black.opacity(0.28)
                            .ignoresSafeArea()
                            .onTapGesture { closeSidebar() }
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }

                    if showSidebar {
                        SidebarView(
                            onNavigate: { destination in
                                handleSidebarNavigation(destination)
                            },
                            onOpenAssistant: {
                                openAssistantFromSidebar()
                            },
                            onClose: { closeSidebar() }
                        )
                        .frame(width: min(320, proxy.size.width * 0.86))
                        .frame(maxHeight: .infinity)
                        .background(Color(.systemBackground))
                        .transition(.move(edge: .leading))
                        .shadow(color: .black.opacity(0.2), radius: 20, x: 8, y: 0)
                        .accessibilityAddTraits(.isModal)
                    }
                }
            }
            .navigationDestination(for: SidebarDestination.self) { destination in
                destinationView(destination)
            }
        }
        .onChange(of: navigationPath) { _, path in
#if DEBUG
            DebugBridgeRuntime.shared.setRootPage(
                path.last?.rawValue ?? "首页"
            )
#endif
            if path.isEmpty {
                destinationWriteLocked = false
            }
        }
        .onChange(of: showSidebar) { _, shown in
#if DEBUG
            if shown {
                DebugBridgeRuntime.shared.pushPage("侧边抽屉")
            } else {
                DebugBridgeRuntime.shared.popPage("侧边抽屉")
            }
#endif
        }
        .onChange(of: showManualAfterSidebarAssistant) { _, shown in
#if DEBUG
            if shown {
                DebugBridgeRuntime.shared.pushPage("手动记账")
            } else {
                DebugBridgeRuntime.shared.popPage("手动记账")
            }
#endif
        }
        .onDisappear {
            pendingSidebarAction?.cancel()
        }
        .sheet(isPresented: $showSidebarAssistant, onDismiss: handleSidebarAssistantDismiss) {
            AssistantSheetView {
                openManualAfterSidebarAssistant = true
            }
        }
        .sheet(isPresented: $showManualAfterSidebarAssistant, onDismiss: handleSidebarManualDismiss) {
            AddView {
                reopenSidebarAssistantAfterManual = true
            }
        }
    }

    // MARK: - 抽屉开合
    private func openSidebar() {
        pendingSidebarAction?.cancel()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) { showSidebar = true }
    }

    private func closeSidebar() {
        pendingSidebarAction?.cancel()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) { showSidebar = false }
    }

    private func handleSidebarNavigation(_ destination: SidebarDestination) {
        closeSidebar()
        if reduceMotion {
            navigationPath.append(destination)
        } else {
            pendingSidebarAction = Task { @MainActor in
                do {
                    try await Task.sleep(for: .milliseconds(220))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                navigationPath.append(destination)
                pendingSidebarAction = nil
            }
        }
    }

    private func openAssistantFromSidebar() {
        closeSidebar()
        if reduceMotion {
            showSidebarAssistant = true
        } else {
            pendingSidebarAction = Task { @MainActor in
                do {
                    try await Task.sleep(for: .milliseconds(220))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                showSidebarAssistant = true
                pendingSidebarAction = nil
            }
        }
    }

    private func handleSidebarAssistantDismiss() {
        guard openManualAfterSidebarAssistant else { return }
        openManualAfterSidebarAssistant = false
        showManualAfterSidebarAssistant = true
    }

    private func handleSidebarManualDismiss() {
        guard reopenSidebarAssistantAfterManual else { return }
        reopenSidebarAssistantAfterManual = false
        showSidebarAssistant = true
    }

    private func navigateImmediately(to destination: SidebarDestination) {
        pendingSidebarAction?.cancel()
        navigationPath.append(destination)
    }

    // MARK: - 目的地
    @ViewBuilder
    private func destinationView(_ destination: SidebarDestination) -> some View {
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
            case .scan:
                ScanView { locked in
                    destinationWriteLocked = locked
                }
                .navigationBarBackButtonHidden(destinationWriteLocked)
            case .settings: SettingsView()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PersistenceStatusBanner()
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
