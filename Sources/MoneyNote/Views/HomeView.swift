import SwiftUI
import PhotosUI
import AVFoundation

// MARK: - 主页
// 结构：顶部行（侧边栏玻璃钮 / 标题 / 账本玻璃切换）→ 统计栏（每日预算圆环 + 统计入口）
//      → 记录明细（按天分组）→ 底部输入条与“+”内联记账菜单。
// 搜索为独立页面（SearchView）。
struct HomeView: View {
    let onOpenSidebar: () -> Void
    var onNavigate: (SidebarDestination) -> Void = { _ in }

    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AccessibilityFocusState private var addMenuFirstFocused: Bool

    @State private var hideAmount = false
    @State private var editingTx: Transaction?
    @State private var showAdd = false
    @State private var showAddMenu = false
    @State private var showAlbumPicker = false
    @State private var albumItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showCameraDenied = false
    @State private var capturedCameraImage: UIImage?
    @State private var scanErrorMessage: String?
    @State private var showAssistant = false
    @State private var pendingAssistantImage: UIImage?
    @State private var openAssistantAfterAdd = false
    @State private var openManualAfterAssistant = false
    @State private var hintIndex = 0
    @State private var showSearch = false

    private var month: String { store.currentMonth() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                headerRow
                statBar
                detailSection
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, showAddMenu ? 204 : 120)
        }
        .scrollIndicators(.hidden)
        .background(Theme.pageBackground.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("记录")
        .safeAreaInset(edge: .bottom) {
            bottomBar
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.bottom, Theme.Spacing.s)
        }
        .persistenceStatusBanner()
        .overlay(alignment: .bottom) {
            if showAddMenu {
                addMenuGrid
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.bottom, 50 + Theme.Spacing.s * 2)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showAdd, onDismiss: handleAddDismiss) {
            AddView {
                openAssistantAfterAdd = true
            }
        }
        .sheet(item: $editingTx) { tx in
            NavigationStack { TransactionDetailView(tx: tx) }
        }
        .sheet(isPresented: $showSearch) {
            SearchView()
        }
        .sheet(isPresented: $showAssistant, onDismiss: handleAssistantDismiss) {
            AssistantSheetView(pendingImage: pendingAssistantImage) {
                openManualAfterAssistant = true
            }
        }
        // 相册：直接开系统相册选择器（不经 ScanView idle 页）
        .photosPicker(isPresented: $showAlbumPicker, selection: $albumItem, matching: .images)
        .onChange(of: albumItem) { _, item in
            guard let item else { return }
            albumItem = nil
            Task { await handleScanImageItem(item) }
        }
        .fullScreenCover(isPresented: $showCamera, onDismiss: handleCameraDismiss) {
            CameraPicker { image in
                capturedCameraImage = image
                showCamera = false
            } onCancel: {
                capturedCameraImage = nil
                showCamera = false
            }
            .ignoresSafeArea()
        }
        .alert("无法使用相机", isPresented: $showCameraDenied) {
            Button("前往设置") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请在系统设置中允许 MoneyNote 使用相机，或改用相册选择消费截图。")
        }
        .alert("识别失败", isPresented: Binding(
            get: { scanErrorMessage != nil },
            set: { if !$0 { scanErrorMessage = nil } }
        )) {
            Button("好", role: .cancel) { scanErrorMessage = nil }
        } message: {
            Text(scanErrorMessage ?? "")
        }
        .onChange(of: showAdd) { _, active in
            syncDebugBridgeOverlay("手动记账", active: active)
        }
        .onChange(of: editingTx?.id) { _, id in
            syncDebugBridgeOverlay("账单详情", active: id != nil)
        }
        .onChange(of: showSearch) { _, active in
            syncDebugBridgeOverlay("搜索", active: active)
        }
        .onChange(of: showCamera) { _, active in
            syncDebugBridgeOverlay("相机", active: active)
        }
#if DEBUG
        .task {
            guard AssistantStreamDemo.shouldAutoOpen, !showAssistant else { return }
            await Task.yield()
            showAssistant = true
        }
#endif
    }

    private func syncDebugBridgeOverlay(_ page: String, active: Bool) {
#if DEBUG
        if active {
            DebugBridgeRuntime.shared.pushPage(page)
        } else {
            DebugBridgeRuntime.shared.popPage(page)
        }
#endif
    }

    private func handleAddDismiss() {
        guard openAssistantAfterAdd else { return }
        openAssistantAfterAdd = false
        showAssistant = true
    }

    private func handleAssistantDismiss() {
        pendingAssistantImage = nil
        guard openManualAfterAssistant else { return }
        openManualAfterAssistant = false
        showAdd = true
    }

    private func handleCameraDismiss() {
        guard let image = capturedCameraImage else { return }
        capturedCameraImage = nil
        handleScanImage(image)
    }

    private func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                await MainActor.run {
                    if granted {
                        showCamera = true
                    } else {
                        showCameraDenied = true
                    }
                }
            }
        case .denied, .restricted:
            showCameraDenied = true
        @unknown default:
            showCameraDenied = true
        }
    }

    /// 相册选完图 → 送进 AI 聊天窗口（AssistantSheetView）识别
    private func handleScanImageItem(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let img = UIImage(data: data) else {
            scanErrorMessage = "图片读取失败，请重试"
            return
        }
        handleScanImage(img)
    }

    /// 把图交给 AI 聊天窗口（当作「给 AI 窗口发一张消费截图」）
    private func handleScanImage(_ image: UIImage) {
        pendingAssistantImage = image
        showAssistant = true
    }

    // MARK: - 顶部行
    private var headerRow: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.s) {
            GlassCircleButton(systemImage: "line.3.horizontal", size: 44, label: "打开侧边栏") {
                onOpenSidebar()
            }

            Text("记录")
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)

            Spacer(minLength: Theme.Spacing.s)

            bookMenu
        }
    }

    // 账本切换：与统计页共用同一按钮和紧凑弹层
    private var bookMenu: some View {
        BookSwitcherButton()
    }

    // MARK: - 统计栏（每日预算圆环 + 统计入口）
    private var statBar: some View {
        GlassCard {
            HStack(alignment: .center, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    monthTitle
                    expenseAmount
                    incomeBalanceRow
                }

                Spacer(minLength: Theme.Spacing.s)

                // 圆环上方：记账统计入口按钮
                VStack(spacing: 6) {
                    Button {
                        onNavigate(.stats)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chart.pie")
                                .font(.caption.weight(.semibold))
                            Text("统计")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .background(GlassCapsuleShape(interactive: true))
                        .clipShape(Capsule(style: .continuous))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看统计")

                    dailyBudgetRing
                }
            }
        }
    }

    private var monthTitle: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(monthTitleText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    hideAmount.toggle()
                }
            } label: {
                Image(systemName: hideAmount ? "eye.slash" : "eye")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(hideAmount ? "显示金额" : "隐藏金额")
        }
    }

    private var monthTitleText: String {
        let parts = month.split(separator: "-")
        let monthNumber = parts.count == 2 ? (Int(parts[1]) ?? 0) : 0
        return "\(monthNumber)月支出"
    }

    private var expenseAmount: some View {
        Text(hideAmount ? "¥••••" : "¥\(Money.grouped(currentSummary.expense))")
            .font(.system(.title, design: .rounded).weight(.bold))
            .foregroundStyle(Theme.expense)
            .monospacedDigit()
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .accessibilityLabel(hideAmount ? "支出金额已隐藏" : "本月支出 \(Money.display(currentSummary.expense)) 元")
    }

    private var incomeBalanceRow: some View {
        HStack(spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("收入").font(.caption).foregroundStyle(.secondary)
                Text(hideAmount ? "¥••••" : "¥\(Money.grouped(currentSummary.income))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.income)
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("结余").font(.caption).foregroundStyle(.secondary)
                Text(hideAmount ? "¥••••" : "¥\(Money.grouped(currentSummary.income - currentSummary.expense))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            }
            Spacer()
        }
    }

    // 每日预算圆环：有月度预算则有进度，否则空态（仅底环 + 提示）
    @ViewBuilder private var dailyBudgetRing: some View {
        if let daily = dailyBudgetCents, daily > 0 {
            let ratio = min(Double(todayExpense) / Double(daily), 1.0)
            let over = todayExpense > daily
            Button {
                onNavigate(.budget)
            } label: {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 7)
                    Circle()
                        .trim(from: 0, to: ratio)
                        .stroke(over ? Theme.danger : Theme.accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(Int((ratio * 100).rounded()))%")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(over ? Theme.danger : .primary)
                            .monospacedDigit()
                        Text("今日")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 66, height: 66)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("今日预算已用 \(Int((ratio * 100).rounded()))%，点击进入预算管理")
        } else {
            Button {
                onNavigate(.budget)
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 7)
                    Text("未设预算")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(width: 66, height: 66)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("未设置预算，点击进入预算管理")
        }
    }

    // MARK: - 记录明细
    private var detailSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text("记录明细")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                Spacer()
            }

            if displayTransactions.isEmpty {
                ContentUnavailableView(
                    "还没有记录",
                    systemImage: "tray",
                    description: Text("点击下方按钮，记下第一笔")
                )
            } else {
                ForEach(dayGroups) { group in
                    daySection(group)
                }
            }
        }
    }

    @ViewBuilder private func daySection(_ group: DayGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DaySectionHeader(
                day: group.day,
                weekday: group.weekday,
                expense: group.expense,
                income: group.income,
                hideAmount: hideAmount
            )
            .padding(.vertical, Theme.Spacing.s)

            VStack(spacing: 0) {
                ForEach(Array(group.transactions.enumerated()), id: \.element.id) { index, tx in
                    transactionRow(tx)
                    if index < group.transactions.count - 1 {
                        Divider().padding(.leading, 56)
                    }
                }
            }
            .padding(.vertical, 4)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
    }

    private func transactionRow(_ tx: Transaction) -> some View {
        Button {
            editingTx = tx
        } label: {
            TransactionRow(
                tx: tx,
                category: store.category(tx.categoryId),
                account: store.account(tx.accountId),
                toAccount: store.account(tx.toAccountId),
                hideAmount: hideAmount
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                withAnimation(reduceMotion ? nil : .snappy) {
                    store.delete(tx.id)
                }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - 底部悬浮胶囊（搜索玻璃钮 + 输入条）
    /// 输入条常驻文案（轮换）
    private let inputHints = ["猜你想问：大额支出有哪些", "猜你想问：上个月开销多少", "猜你想问：我要怎么省钱", "猜你想问：本月分类排行"]

    private var bottomBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            GlassCircleButton(systemImage: "magnifyingglass", size: 50, label: "搜索") {
                showSearch = true
            }

            HStack(spacing: 0) {
                Button {
                    showAssistant = true
                } label: {
                    HStack(spacing: Theme.Spacing.s) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                        Text(inputHints[hintIndex % inputHints.count])
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 16)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("记账查账，问问题")

                Button {
                    toggleAddMenu()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 50, height: 50)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("记一笔")
                .accessibilityValue(showAddMenu ? "已展开" : "已收起")
                .accessibilityHint(
                    showAddMenu
                        ? "收起记账方式"
                        : "展开手动记账、拍照、相册和导入导出"
                )
            }
            .background(GlassCapsuleShape())
            .clipShape(Capsule(style: .continuous))
        }
        .task(id: reduceMotion) {
            if reduceMotion {
                hintIndex = 0
                return
            }
            // 猜你想问文案轮换
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.3)) {
                    hintIndex = (hintIndex + 1) % inputHints.count
                }
            }
        }
    }

    private var addMenuGrid: some View {
        LazyVGrid(columns: addMenuGridColumns, spacing: Theme.Spacing.s) {
            addMenuButton("手动", "square.and.pencil") {
                closeAddMenu()
                showAdd = true
            }
            .accessibilityFocused($addMenuFirstFocused)
            .onAppear { addMenuFirstFocused = true }
            addMenuButton("拍照", "camera.fill") {
                closeAddMenu()
                requestCamera()
            }
            addMenuButton("相册", "photo.on.rectangle") {
                closeAddMenu()
                showAlbumPicker = true
            }
            addMenuButton("导入导出", "square.and.arrow.up") {
                closeAddMenu()
                onNavigate(.importExport)
            }
        }
    }

    private var addMenuGridColumns: [GridItem] {
        let count: Int
        switch dynamicTypeSize {
        case .xSmall, .small, .medium, .large, .xLarge:
            count = 4
        default:
            count = 2
        }
        return Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.s), count: count)
    }

    private func closeAddMenu() {
        addMenuFirstFocused = false
        showAddMenu = false
    }

    private func toggleAddMenu() {
        if showAddMenu {
            addMenuFirstFocused = false
            withAnimation(reduceMotion ? nil : .snappy) {
                showAddMenu = false
            }
        } else {
            withAnimation(reduceMotion ? nil : .snappy) {
                showAddMenu = true
            }
        }
    }

    /// 内联展开的液态玻璃记账方式按钮
    private func addMenuButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(Theme.accent)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Theme.Spacing.xs)
            .padding(.vertical, Theme.Spacing.s)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background {
                GlassRoundedRect(radius: Theme.Radius.card, interactive: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - 派生数据
    private var currentSummary: (income: Int, expense: Int) {
        store.summary(month: month)
    }

    private var todayExpense: Int {
        let today = AppDate.dayString()
        return store.currentTransactions
            .filter { AppDate.dayPart($0.date) == today && $0.type == .expense }
            .reduce(0) { $0 + abs($1.amountCents) }
    }

    private var totalBudgetCents: Int? {
        guard let budget = store.budget(month: month), budget.totalCents > 0 else { return nil }
        return budget.totalCents
    }

    /// 每日预算 = 月度预算 / 当月天数；无月预算则 nil（圆环空态）。
    private var dailyBudgetCents: Int? {
        guard let total = totalBudgetCents else { return nil }
        guard let date = AppDate.parseMonth(month) else { return total / 30 }
        let days = Calendar(identifier: .gregorian).range(of: .day, in: .month, for: date)?.count ?? 30
        return total / max(days, 1)
    }

    /// 首页明细：当前账本的所有交易（不按月过滤）。顶部统计仍是当月（currentSummary）。
    private var displayTransactions: [Transaction] {
        store.currentTransactions
    }

    private var dayGroups: [DayGroup] {
        Dictionary(grouping: displayTransactions) { AppDate.dayPart($0.date) }
            .map { key, txs -> DayGroup in
                let expense = txs.filter { $0.type == .expense }.reduce(0) { $0 + abs($1.amountCents) }
                let income = txs.filter { $0.type == .income }.reduce(0) { $0 + abs($1.amountCents) }
                return DayGroup(
                    day: key,
                    weekday: DaySectionHeader.weekdayLabel(for: key),
                    expense: expense,
                    income: income,
                    transactions: txs.sorted { $0.createdAt > $1.createdAt }
                )
            }
            .sorted { $0.day > $1.day }
    }

}

// MARK: - 按天分组模型
private struct DayGroup: Identifiable {
    let day: String
    let weekday: String
    let expense: Int
    let income: Int
    let transactions: [Transaction]
    var id: String { day }
}

// MARK: - 日分组标题
private struct DaySectionHeader: View {
    let day: String
    let weekday: String
    let expense: Int
    let income: Int
    let hideAmount: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text("\(dayLabel) \(weekday)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: Theme.Spacing.s)
            Text(hideAmount ? "支••••" : "支¥\(Money.display(expense))")
                .font(.caption).foregroundStyle(Theme.expense).monospacedDigit()
            if !hideAmount {
                Text("|").font(.caption).foregroundStyle(.tertiary)
                Text("收¥\(Money.display(income))")
                    .font(.caption).foregroundStyle(Theme.income).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            hideAmount
                ? "\(dayLabel) \(weekday)，金额已隐藏"
                : "\(dayLabel) \(weekday)，支出 \(Money.display(expense)) 元，收入 \(Money.display(income)) 元"
        )
    }

    private var dayLabel: String {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return day }
        return "\(parts[0])年\(m)月\(d)日"
    }

    static func weekdayLabel(for day: String) -> String {
        guard let date = parse(day) else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "EEE"
        return formatter.string(from: date).replacingOccurrences(of: "星期", with: "周")
    }

    static func parse(_ day: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: day)
    }
}

#Preview {
    HomeView(onOpenSidebar: {})
        .environment(Store())
}
