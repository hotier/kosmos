import SwiftUI
import PhotosUI

// MARK: - 首页底部输入条 → 「记账查账，问问题」面板
/// 问账走固定查询；文字和图片记账共用草稿校验、自动入账、幂等提交与撤销。
/// 顶部：关闭 + 模式菜单 + 新对话；消息画布 + 底部玻璃 composer。
struct AssistantSheetView: View {
    @Environment(Store.self) private var store
    @Environment(AssistantChatModel.self) private var chat
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 进入时带一张图（来自首页的相册/拍照 → 当作「给 AI 窗口发了一张消费截图」）
    var pendingImage: UIImage? = nil
    /// 点「手动记账」→ 让首页打开 AddView
    var onManual: () -> Void = {}

    private var messages: [ChatMessage] { chat.messages }
    private var isSending: Bool { chat.isRunning }
    private var isCommitting: Bool { chat.isCommitting }

    @State private var input = ""
    @State private var didHandlePending = false
    @State private var isSheetActive = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var activeTask: Task<Void, Never>?
    @State private var imagePreview: ReceiptImagePreviewItem?
    @State private var isNearBottom = true
    @State private var isScrollingToBottom = false
    @FocusState private var inputFocused: Bool
#if DEBUG
    @State private var didStartDebugStreamDemo = false
#endif

    private let quickQuestions: [AssistantSuggestion] = [
        AssistantSuggestion(
            title: "上个月开销多少",
            subtitle: "快速查看月度支出",
            prompt: "上个月开销多少"
        ),
        AssistantSuggestion(
            title: "本月分类排行",
            subtitle: "找到花得最多的类别",
            prompt: "本月分类排行"
        ),
        AssistantSuggestion(
            title: "我要怎么省钱",
            subtitle: "结合账本给出节省建议",
            prompt: "我要怎么省钱"
        ),
    ]

    private var hasConversationItems: Bool {
        !messages.isEmpty || chat.resumableTaskId != nil || chat.pendingConfirmation != nil
    }

    private var canStartNewConversation: Bool {
        chat.canStartNewConversation
            && (!messages.isEmpty || chat.resumableTaskId != nil || !chat.pendingImages.isEmpty)
    }

    private var newConversationHint: String {
        guard chat.canStartNewConversation else {
            return "当前任务进行中，暂不能新建对话"
        }
        guard !messages.isEmpty || chat.resumableTaskId != nil || !chat.pendingImages.isEmpty else {
            return "当前没有可清空的对话"
        }
        return "清空当前对话并重新开始"
    }

    private var conversationViewportID: Bool {
        hasConversationItems
    }

    private var thinkingBinding: Binding<Bool> {
        Binding(
            get: { chat.thinkingEnabled },
            set: { chat.thinkingEnabled = $0 }
        )
    }

    private var reasoningModeTitle: String {
        chat.thinkingEnabled ? "深度思考" : "快速"
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                messageList(proxy: proxy)
                    .persistenceStatusBanner()
                    .background(Color(.systemGroupedBackground).ignoresSafeArea())
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        composerArea(proxy: proxy)
                    }
                    .navigationTitle("记账查账")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button {
                                closeSheet()
                            } label: {
                                Image(systemName: "xmark").font(.body.weight(.semibold))
                            }
                            .disabled(isCommitting)
                            .accessibilityLabel("关闭")
                            .accessibilityHint(isCommitting ? "正在写入账本，暂不能关闭" : "")
                        }
                        ToolbarItem(placement: .principal) {
                            Menu {
                                Button {
                                    thinkingBinding.wrappedValue = false
                                } label: {
                                    HStack {
                                        Label("快速", systemImage: "bolt.fill")
                                        Spacer()
                                        if !chat.thinkingEnabled {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                                .disabled(isSending || isCommitting)

                                Button {
                                    thinkingBinding.wrappedValue = true
                                } label: {
                                    HStack {
                                        Label("深度思考", systemImage: "brain")
                                        Spacer()
                                        if chat.thinkingEnabled {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                                .disabled(isSending || isCommitting)

                                Divider()

                                Button {
                                    openManualAccounting()
                                } label: {
                                    Label("手动记账", systemImage: "square.and.pencil")
                                }
                                .disabled(isCommitting)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("记账查账 · \(reasoningModeTitle)")
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    Image(systemName: "chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel(
                                "记账查账，模式：\(reasoningModeTitle)"
                            )
                            .accessibilityHint(
                                "快速模式优先直接回答；深度思考会进行更多账本查证与综合分析。"
                                    + "点按切换，或手动记账"
                            )
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                startNewConversation()
                            } label: {
                                Image(systemName: "square.and.pencil")
                                    .font(.body.weight(.medium))
                            }
                            .disabled(!canStartNewConversation)
                            .accessibilityLabel("新对话")
                            .accessibilityHint(newConversationHint)
                        }
                    }
                    .photosPicker(isPresented: $showPhotoPicker, selection: $pickerItem, matching: .images)
                    .onAppear {
                        isSheetActive = true
#if DEBUG
                        DebugBridgeRuntime.shared.pushPage("AI 助手")
#endif
                        if !didHandlePending {
                            didHandlePending = true
                            if let img = pendingImage { chat.enqueuePendingImage(img) }
                        }
                        startNextPendingImageIfNeeded()
#if DEBUG
                        startDebugStreamDemoIfNeeded()
#endif
                    }
                    .onChange(of: pickerItem) { _, item in
                        guard let item else { return }
                        pickerItem = nil
                        loadPickedImage(item)
                    }
                    .onChange(of: chat.isRunning) { _, running in
                        guard !running else { return }
                        startNextPendingImageIfNeeded()
                    }
                    .onChange(of: chat.pendingImages.map(\.id)) { _, _ in
                        startNextPendingImageIfNeeded()
                    }
                    .onDisappear {
                        isSheetActive = false
#if DEBUG
                        DebugBridgeRuntime.shared.popPage("AI 助手")
#endif
                        chat.cancelRequested = true
                        chat.cancelPendingConfirmation()
                        chat.clearPendingImages()
                        if !isCommitting {
                            activeTask?.cancel()
                        }
                    }
            }
        }
        .interactiveDismissDisabled(isCommitting)
        .fullScreenCover(item: $imagePreview) { item in
            ReceiptImageViewer(item: item)
        }
    }

    private func closeSheet() {
        guard !isCommitting else { return }
        dismiss()
    }

    private func openManualAccounting() {
        guard !isCommitting else { return }
        dismiss()
        onManual()
    }

    private func startNewConversation() {
        guard canStartNewConversation, chat.startNewConversation() else { return }
        input = ""
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            isNearBottom = true
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        isNearBottom = true
        let scroll = {
            proxy.scrollTo(AssistantScrollAnchor.bottom, anchor: .bottom)
        }
        if animated, !reduceMotion {
            isScrollingToBottom = true
            withAnimation(.easeOut(duration: 0.24), scroll)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(280))
                isScrollingToBottom = false
            }
        } else {
            scroll()
        }
    }

    private func messageList(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if messages.isEmpty {
                    emptyState
                }
                ForEach(messages) { m in
                    bubble(m).id(m.id)
                }
                if chat.resumableTaskId != nil {
                    resumeBar
                }
                if let conf = chat.pendingConfirmation {
                    confirmationBar(conf)
                }
                Color.clear
                    .frame(height: 1)
                    .id(AssistantScrollAnchor.bottom)
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
        .scrollDismissesKeyboard(.interactively)
        .task(id: conversationViewportID) {
            guard hasConversationItems else { return }
            await Task.yield()
            scrollToBottom(proxy, animated: false)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 24
        } action: { _, nearBottom in
            if !isScrollingToBottom || nearBottom {
                isNearBottom = nearBottom
            }
        }
        .onChange(of: scrollSignature) { _, _ in
            guard let last = messages.last else { return }
            if last.role == .user || isNearBottom {
                scrollToBottom(proxy, animated: false)
            }
        }
        .onChange(of: chat.pendingConfirmation?.id) { _, confirmationID in
            guard confirmationID != nil else { return }
            inputFocused = false
            scrollToBottom(proxy, animated: !reduceMotion)
        }
        .onChange(of: chat.resumableTaskId) { _, taskID in
            guard taskID != nil, isNearBottom else { return }
            scrollToBottom(proxy, animated: !reduceMotion)
        }
    }

    private var suggestionColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: Theme.Spacing.s)]
        }
        return [
            GridItem(.flexible(), spacing: Theme.Spacing.s),
            GridItem(.flexible(), spacing: Theme.Spacing.s),
        ]
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.m) {
            VStack(spacing: Theme.Spacing.s) {
                Image(systemName: "sparkles")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text("有什么想问的？")
                    .font(.title3.weight(.semibold))
                Text("可以问账、记一笔，或发送消费截图。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Theme.Spacing.xl)

            LazyVGrid(columns: suggestionColumns, spacing: Theme.Spacing.s) {
                ForEach(quickQuestions) { suggestion in
                    Button {
                        send(suggestion.prompt)
                    } label: {
                        HStack(spacing: Theme.Spacing.s) {
                            Text(suggestion.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: Theme.Spacing.xs)
                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(suggestion.title)
                    .accessibilityHint(suggestion.subtitle)
                }
            }
        }
        .padding(.bottom, Theme.Spacing.l)
    }

    private var scrollSignature: String {
        let last = messages.last
        return [
            String(messages.count),
            String(last?.text.count ?? 0),
            String(last?.steps.count ?? 0),
            String(last?.reasoningText.count ?? 0),
        ].joined(separator: ":")
    }

    @ViewBuilder
    private func bubble(_ m: ChatMessage) -> some View {
        let isUser = m.role == .user
        let isActive = isSending && m.id == messages.last?.id
        let process = AssistantProcessPresentation.model(
            for: m.steps,
            terminalState: m.stepsTerminalState,
            isActive: isActive
        )
        let transaction = m.createdTxId.flatMap { id in
            store.transactions.first(where: { $0.id == id })
        }
        let receiptImage: UIImage? = {
            if let uri = m.receiptUri, let image = ReceiptStore.load(uri) {
                return image
            }
            guard let uri = transaction?.receiptUri else { return nil }
            return ReceiptStore.load(uri)
        }()
        let hasReceipt = !isUser && (m.createdTxId != nil || m.commitID != nil || m.receiptIssue != nil)
        let isReviewingBill = !isUser && m.bill != nil && !m.confirmed && !hasReceipt
        let receiptIssue = resolvedReceiptIssue(for: m, transaction: transaction)
        let isRichCard = !isUser && (m.bill != nil || transaction != nil || hasReceipt)
        let takesFullWidth = isRichCard || process.hasContent
        HStack(alignment: .bottom, spacing: Theme.Spacing.s) {
            if isUser { Spacer(minLength: 48) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: Theme.Spacing.s) {
                if !isUser, process.hasContent {
                    stepsBlock(m, process: process, isActive: isActive)
                }
                if let img = m.image {
                    // 用户发送的消费截图
                    Button {
                        imagePreview = ReceiptImagePreviewItem(
                            image: img,
                            title: "消费截图"
                        )
                    } label: {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 180, maxHeight: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 28, height: 28)
                                    .background(Color.black.opacity(0.58), in: Circle())
                                    .padding(8)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看发送的消费截图")
                    .accessibilityHint("全屏查看，可双指缩放或双击放大")
                } else if isReviewingBill, let bill = m.bill {
                    ChatBillReviewCard(
                        bill: Binding(
                            get: {
                                chat.messages.first(where: { $0.id == m.id })?.bill ?? bill
                            },
                            set: { updated in
                                guard let index = chat.messages.firstIndex(where: { $0.id == m.id }) else { return }
                                chat.messages[index].bill = updated
                                chat.messages[index].reviewNotes = []
                            }
                        ),
                        catalog: store.entryCatalog,
                        categories: store.categories,
                        accounts: store.accounts,
                        notes: m.reviewNotes,
                        isConfirming: m.isConfirming,
                        isBusy: m.isConfirming || isSending,
                        receiptImage: receiptImage
                    ) {
                        confirmBill(messageID: m.id)
                    } onOpenReceipt: {
                        guard let receiptImage else { return }
                        imagePreview = ReceiptImagePreviewItem(
                            image: receiptImage,
                            title: "账单原图"
                        )
                    }
                } else if hasReceipt, !m.undone, let transaction {
                    transactionReceiptCard(
                        transaction,
                        commitID: m.commitID,
                        issue: receiptIssue,
                        wasReplayed: m.wasReplayed,
                        receiptImage: receiptImage
                    )
                } else if hasReceipt, !m.undone {
                    receiptUnavailableCard(
                        m,
                        issue: receiptIssue ?? .transactionDeleted,
                        receiptImage: receiptImage
                    )
                } else if let bill = m.bill {
                    billCard(
                        bill,
                        confirmed: m.confirmed,
                        createdTxId: m.createdTxId,
                        commitID: m.commitID,
                        undone: m.undone
                    )
                } else if m.undone, m.commitID != nil {
                    Label("这笔自动记账已撤销，不会计入账本。", systemImage: "arrow.uturn.backward.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !m.text.isEmpty {
                    if isUser {
                        Text(m.text)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                Color(.secondarySystemFill),
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                            )
                            .textSelection(.enabled)
                    } else {
                        AssistantMarkdownView(text: m.text)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
            if !isUser { Spacer(minLength: takesFullWidth ? 0 : 48) }
        }
    }

    // MARK: - 「过程」折叠块
    /// 折叠块只承载深度思考内容：没有思考正文时只显示当前/最终状态，
    /// 不提供展开入口；加载模型、读取图片等临时阶段只在顶部状态里更新。
    @ViewBuilder
    private func stepsBlock(
        _ m: ChatMessage,
        process: AssistantProcessDisplayModel,
        isActive: Bool
    ) -> some View {
        let idx = chat.messages.firstIndex { $0.id == m.id }
        let binding = Binding<Bool>(
            get: { idx.map { chat.messages[$0].stepsExpanded } ?? false },
            set: { v in if let idx { chat.messages[idx].stepsExpanded = v } }
        )
        let hasReasoning = !m.reasoningText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        let header = HStack(spacing: Theme.Spacing.s) {
            if isActive {
                if process.activities.last?.state == .waitingConfirmation {
                    Image(systemName: "hand.raised")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                } else {
                    AssistantThinkingOrb(
                        state: orbState(for: process),
                        size: 22
                    )
                }
            } else {
                Image(systemName: process.terminalIconName)
                    .font(.caption)
                    .foregroundStyle(process.needsWarning ? Theme.warning : .secondary)
            }
            HStack(spacing: 5) {
                Text(process.headerTitle)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
                if hasReasoning {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(binding.wrappedValue ? 90 : 0))
                        .fixedSize()
                        .layoutPriority(1)
                }
            }
        }
        VStack(alignment: .leading, spacing: 0) {
            if hasReasoning {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) {
                        binding.wrappedValue.toggle()
                    }
                } label: {
                    header
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("思考过程")
                .accessibilityValue(binding.wrappedValue ? "已展开" : "已折叠")
                .accessibilityHint("点按展开或收起思考过程")
            } else {
                header
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityElement(children: .combine)
            }

            if hasReasoning, binding.wrappedValue {
                VStack(alignment: .leading, spacing: 6) {
                    Label("思考过程", systemImage: "brain")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(m.reasoningText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 10)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Color.secondary.opacity(0.25))
                        .frame(width: 2)
                }
                .padding(.leading, 6)
                .padding(.bottom, Theme.Spacing.s)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func orbState(
        for process: AssistantProcessDisplayModel
    ) -> AssistantThinkingOrb.State {
        let activity = process.activities.last(where: { $0.state == .running })
            ?? process.activities.last
        switch activity?.kind {
        case .query, .recognizeReceipt:
            return .searching
        default:
            return .thinking
        }
    }

    // MARK: - 自动入账回执卡
    private func resolvedReceiptIssue(
        for message: ChatMessage,
        transaction: Transaction?
    ) -> ChatMessage.ReceiptIssue? {
        let hasReceipt = message.createdTxId != nil
            || message.commitID != nil
            || message.receiptIssue != nil
        guard hasReceipt, !message.undone else { return nil }
        if let transaction {
            if message.receiptIssue == .transactionModified {
                return .transactionModified
            }
            if let snapshot = message.committedTransactionSnapshot,
               snapshot != transaction {
                return .transactionModified
            }
            if message.receiptIssue == .undoRecordUnavailable {
                return .undoRecordUnavailable
            }
            return nil
        }
        return .transactionDeleted
    }

    private func transactionReceiptCard(
        _ transaction: Transaction,
        commitID: String?,
        issue: ChatMessage.ReceiptIssue?,
        wasReplayed: Bool,
        receiptImage: UIImage?
    ) -> some View {
        let categoryName = store.category(transaction.categoryId)?.name ?? "未分类"
        let accountName = store.account(transaction.accountId)?.name
        let bookName = store.books.first(where: { $0.id == transaction.bookId })?.name
        let title: String
        let symbol: String
        let statusColor: Color
        switch issue {
        case .some(.transactionModified):
            title = "交易已修改"
            symbol = "pencil.circle.fill"
            statusColor = Theme.warning
        case .some(.undoRecordUnavailable):
            title = "无法自动撤销"
            symbol = "exclamationmark.triangle.fill"
            statusColor = Theme.warning
        case .some(.transactionDeleted):
            title = "交易已删除"
            symbol = "trash.circle.fill"
            statusColor = Theme.danger
        case .none:
            if wasReplayed {
                title = "命中此前记录"
                symbol = "clock.arrow.circlepath"
                statusColor = Theme.accent
            } else {
                title = "本次新入账"
                symbol = "checkmark.circle.fill"
                statusColor = Theme.income
            }
        }
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(statusColor)
                .accessibilityLabel(
                    issue == nil && wasReplayed ? "命中此前记录，未重复写入" : title
                )

            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(verbatim: "\(transaction.signPrefix)¥\(Money.display(transaction.amountCents))")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Theme.amountColor(for: transaction.type))
                    .monospacedDigit()
                Spacer(minLength: Theme.Spacing.s)
                Text(transaction.type.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.color(for: transaction.type))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.color(for: transaction.type).opacity(0.12), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(transaction.merchantOrNote.isEmpty ? "未填写交易方" : transaction.merchantOrNote)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text(
                    [transaction.date, categoryName, accountName, transaction.location]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                if let bookName, !bookName.isEmpty {
                    Text(bookName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            if let receiptImage {
                ChatReceiptPreview(
                    image: receiptImage,
                    title: "账单原图"
                ) {
                    imagePreview = ReceiptImagePreviewItem(
                        image: receiptImage,
                        title: "账单原图"
                    )
                }
            }

            if let issue {
                receiptIssueNotice(issue)
            }

            if issue == nil, wasReplayed {
                Label(
                    "此前已入账，本次未重复写入；仍可查看或撤销。",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if issue == nil, let commitID {
                HStack {
                    Spacer()
                    Button {
                        undoCommit(commitID)
                    } label: {
                        Label("撤销记账", systemImage: "arrow.uturn.backward")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isSending)
                    .accessibilityLabel("撤销这笔记账")
                }
            }
        }
        .padding(Theme.Spacing.m)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
    }

    private func receiptIssueNotice(_ issue: ChatMessage.ReceiptIssue) -> some View {
        let text: String
        let symbol: String
        switch issue {
        case .transactionDeleted:
            text = "这笔交易已不在账本中，回执与撤销操作均已失效。"
            symbol = "trash"
        case .transactionModified:
            text = "交易已在账本中修改，以上为最新内容；自动撤销不再适用。"
            symbol = "pencil"
        case .undoRecordUnavailable:
            text = "未找到对应的提交记录，无法自动撤销；以上为账本最新内容。"
            symbol = "exclamationmark.triangle"
        }
        return Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(Theme.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func receiptUnavailableCard(
        _ message: ChatMessage,
        issue: ChatMessage.ReceiptIssue,
        receiptImage: UIImage?
    ) -> some View {
        let title: String
        let symbol: String
        let description: String
        let statusColor: Color
        switch issue {
        case .transactionDeleted:
            title = "交易已删除"
            symbol = "trash.circle.fill"
            description = "这笔记录已不在账本中，回执已失效，无法撤销。"
            statusColor = Theme.danger
        case .transactionModified:
            title = "交易状态已变化"
            symbol = "pencil.circle.fill"
            description = "当前账本中未找到可用的回执交易，自动撤销已隐藏。"
            statusColor = Theme.warning
        case .undoRecordUnavailable:
            title = "交易记录不可用"
            symbol = "exclamationmark.triangle.fill"
            description = "未找到对应的账本交易与提交记录，自动撤销已隐藏。"
            statusColor = Theme.warning
        }
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(statusColor)
            Text(description)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let receiptImage {
                ChatReceiptPreview(
                    image: receiptImage,
                    title: "账单原图"
                ) {
                    imagePreview = ReceiptImagePreviewItem(
                        image: receiptImage,
                        title: "账单原图"
                    )
                }
            }
            if let snapshot = message.committedTransactionSnapshot {
                Text("原记录：\(receiptSummaryText(for: snapshot))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else if let bill = message.bill {
                Text("原记录：\(receiptSummaryText(for: bill))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(Theme.Spacing.m)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
    }

    private func receiptSummaryText(for transaction: Transaction) -> String {
        let merchant = transaction.merchantOrNote.isEmpty ? "未填写交易方" : transaction.merchantOrNote
        return "\(merchant) · \(transaction.type.displayName) ¥\(Money.display(transaction.amountCents)) · \(transaction.date)"
    }

    private func receiptSummaryText(for bill: BillInfo) -> String {
        let cents = bill.amount.map { Int((abs($0) * 100).rounded()) } ?? 0
        let merchant = (bill.merchant?.isEmpty == false ? bill.merchant : nil) ?? "未填写交易方"
        return "\(merchant) · \(bill.type.displayName) ¥\(Money.display(cents))"
    }

    // MARK: - 账单确认卡
    private func billCard(
        _ bill: BillInfo,
        confirmed: Bool,
        createdTxId: String? = nil,
        commitID: String? = nil,
        undone: Bool = false
    ) -> some View {
        // 已创建的账单 → 用真实 Transaction 展示更完整的最新信息
        let tx = createdTxId.flatMap { id in store.transactions.first(where: { $0.id == id }) }
        let created = tx != nil && createdTxId != nil && !undone
        let cents = tx?.amountCents ?? bill.amount.map { Int((abs($0) * 100).rounded()) } ?? 0
        let displayType = tx?.type ?? bill.type
        let categoryName = store.category(
            tx?.categoryId
                ?? BillInfo.mapCategory(bill.category, categories: store.categories, type: bill.type)
        )?.name ?? (bill.category ?? "未分类")
        let timeText = tx?.date ?? (AppDate.minute(fromISO: bill.time) ?? "")
        let merchantText = tx?.merchantOrNote ?? (bill.merchant ?? "")
        let bookName: String = {
            guard let tx else { return "" }
            return store.books.first(where: { $0.id == tx.bookId })?.name ?? ""
        }()
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: 6) {
                Image(systemName: created ? "checkmark.circle.fill" : "sparkles")
                    .foregroundStyle(created ? Theme.income : Theme.accent)
                Text(created ? "已为你创建账单" : "识别到").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "¥\(Money.display(cents))")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(Theme.amountColor(for: displayType))
                Text(categoryName).font(.subheadline).foregroundStyle(.secondary)
            }
            // 简单的一份账单信息：时间 | 商户
            if !timeText.isEmpty || !merchantText.isEmpty {
                Text([timeText, merchantText].filter { !$0.isEmpty }.joined(separator: " | "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !bookName.isEmpty {
                Text(bookName)
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color(.tertiarySystemGroupedBackground),
                                in: Capsule())
                    .foregroundStyle(.secondary)
            }
            if created {
                HStack {
                    Label("已记账", systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(Theme.income)
                    Spacer()
                    if let commitID {
                        Button {
                            undoCommit(commitID)
                        } label: {
                            Label("撤销记账", systemImage: "arrow.uturn.backward")
                                .font(.footnote.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSending)
                        .accessibilityLabel("撤销这笔记账")
                    }
                }
            } else if undone {
                Label("已撤销", systemImage: "arrow.uturn.backward.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if confirmed {
                Label("已记账", systemImage: "checkmark.circle.fill")
                    .font(.subheadline).foregroundStyle(Theme.income)
            } else {
                Label("等待核对", systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(Theme.warning)
            }
        }
        .padding(Theme.Spacing.m)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    // MARK: - 「重新执行」条（V2 失败任务可安全重试）
    private var resumeBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("上次请求没有完成")
                    .font(.footnote.weight(.semibold))
                if let task = chat.recentTasks.first(where: { $0.id == chat.resumableTaskId }) {
                    Text(task.question)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Theme.Spacing.s)
            Button("重试") { resumeLastTask() }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.small)
            Button {
                chat.resumableTaskId = nil
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("忽略上次任务")
        }
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, Theme.Spacing.xs)
        .padding(.vertical, Theme.Spacing.s)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
    }

    // MARK: - 写操作确认卡（由执行器要求，不是模型自觉）
    /// sideEffect == .destructive（删除）时文案更重，需明确二次确认。
    @ViewBuilder
    private func confirmationBar(_ conf: AgentConfirmation) -> some View {
        let destructive = conf.sideEffect == .destructive
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: 6) {
                Image(systemName: destructive ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                    .foregroundStyle(destructive ? Theme.danger : Theme.warning)
                Text(destructive ? "确认要删除吗？（不可恢复）" : "确认执行这个操作？")
                    .font(.subheadline.weight(.semibold))
            }
            Text(conf.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack(spacing: Theme.Spacing.s) {
                Button("取消") { chat.respondConfirmation(false) }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, minHeight: 44)
                Button(destructive ? "确认删除" : "确认") { chat.respondConfirmation(true) }
                    .buttonStyle(.borderedProminent)
                    .tint(destructive ? Theme.danger : Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(Theme.Spacing.m)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    // MARK: - Composer
    private var trimmedInput: String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canAttachImage: Bool {
        !isSending && !isCommitting && chat.pendingImages.isEmpty && activeTask == nil
    }

    private func composerArea(proxy: ScrollViewProxy) -> some View {
        composer
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, Theme.Spacing.s)
            .background(alignment: .bottom) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .overlay(alignment: .topTrailing) {
                if !isNearBottom, hasConversationItems {
                    Button {
                        scrollToBottom(proxy, animated: true)
                    } label: {
                        Label("回到底部", systemImage: "arrow.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            }
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, Theme.Spacing.m)
                    .offset(y: -44)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    .accessibilityLabel("回到底部")
                }
            }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if !chat.pendingImages.isEmpty {
                pendingImagesBar
            }
            HStack(alignment: .bottom, spacing: 4) {
                composerMenu

                TextField("输入问题或记账内容…", text: $input, axis: .vertical)
                    .focused($inputFocused)
                    .lineLimit(1...5)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityLabel("输入问题或记账内容")

                composerActionButton
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
        .background(GlassRoundedRect(radius: 28))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private var composerMenu: some View {
        Menu {
            Button {
                showPhotoPicker = true
            } label: {
                Label("照片图库", systemImage: "photo.on.rectangle")
            }
            .disabled(!canAttachImage)

            Divider()

            Button {
                openManualAccounting()
            } label: {
                Label("手动记账", systemImage: "square.and.pencil")
            }
            .disabled(isCommitting)
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .foregroundStyle(isCommitting ? .tertiary : .primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加图片或切换记账方式")
    }

    @ViewBuilder
    private var composerActionButton: some View {
        if isSending {
            Button(action: stopCurrentRequest) {
                if chat.cancelRequested || isCommitting {
                    ProgressView()
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44)
                } else {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44)
                }
            }
            .disabled(chat.cancelRequested || isCommitting)
            .accessibilityLabel(
                isCommitting
                    ? "正在写入账本"
                    : (chat.cancelRequested ? "正在停止" : "停止")
            )
        } else {
            let canSend = !trimmedInput.isEmpty
            Button {
                send(input)
            } label: {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(canSend ? .white : .secondary)
                    .frame(width: 36, height: 36)
                    .background(
                        canSend ? Theme.accent : Color(.tertiarySystemFill),
                        in: Circle()
                    )
                    .frame(width: 44, height: 44)
            }
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    private var pendingImagesBar: some View {
        let pending = chat.pendingImages
        return HStack(spacing: 10) {
            if let first = pending.first {
                Image(uiImage: first.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        if pending.count > 1 {
                            Text("+\(pending.count - 1)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Theme.accent, in: Capsule())
                                .offset(x: 4, y: 4)
                        }
                    }
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("待识别 \(pending.count) 张消费截图")
                    .font(.footnote.weight(.semibold))
                Text(isSending ? "当前任务结束后依次识别" : "即将开始识别")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Spacing.xs)
            Button {
                chat.clearPendingImages()
            } label: {
                Text("清空")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清空排队的消费截图")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.top, 4)
    }

    // MARK: - 发送图片（相册/拍照）→ 识别 → 创建账单
    private func startNextPendingImageIfNeeded() {
        guard isSheetActive,
              !chat.isRunning,
              activeTask == nil,
              let pending = chat.dequeuePendingImage() else {
            return
        }
        chat.messages.append(ChatMessage(role: .user, text: "", image: pending.image))
        startImageTask { pending.image }
    }

    private func sendImage(_ image: UIImage) {
        chat.enqueuePendingImage(image)
        startNextPendingImageIfNeeded()
    }

    private func loadPickedImage(_ item: PhotosPickerItem) {
        guard !isSending, !isCommitting, chat.pendingImages.isEmpty, activeTask == nil else { return }
        startImageTask {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                throw AssistantImageLoadError.invalidData
            }
            chat.messages.append(ChatMessage(role: .user, text: "", image: image))
            return image
        }
    }

    private func startImageTask(
        loader: @escaping @MainActor () async throws -> UIImage
    ) {
        chat.isRunning = true
        chat.isCommitting = false
        chat.cancelRequested = false
        let store = self.store
        let chat = self.chat
        diagLog("AssistantSheet", "发送图片 → 开始识别", category: .ai)
        activeTask = Task { @MainActor in
            var assistantMessageID: UUID?
            defer {
                chat.isCommitting = false
                activeTask = nil
                chat.cancelRequested = false
                chat.isRunning = false
            }
            do {
                let image = try await loader()
                try Task.checkCancellation()
                guard !chat.cancelRequested else { throw CancellationError() }
                let placeholder = ChatMessage(
                    role: .assistant,
                    text: "",
                    steps: [
                        AgentStep(
                            kind: .thinking,
                            text: VisionRecognitionStage.preparingImage.statusText
                        ),
                    ]
                )
                chat.messages.append(placeholder)
                assistantMessageID = placeholder.id
                let placeholderID = placeholder.id
                let onProgress: VisionRecognitionProgressHandler = { stage in
                    await MainActor.run {
                        chat.updateAssistantStatus(stage.statusText, for: placeholderID)
                    }
                }
                let extractor = AIExtractor(settings: store.settings.ai, categories: store.categories)
                let attachment = ReceiptStore.saveWithFingerprint(image)
                async let automaticLocation = LocationService.shared.currentPlaceNameIfEnabled(
                    store.settings.locationEnabled
                )
                let batch = try await extractor.extractBatch(image: image, onProgress: onProgress)
                let captureLocation = await automaticLocation
                try Task.checkCancellation()
                guard !chat.cancelRequested else { throw CancellationError() }
                diagLog(
                    "AssistantSheet",
                    "图片识别返回 \(batch.bills.count) 笔，引擎=\(batch.engine.rawValue)",
                    category: .ai
                )
                guard !batch.bills.isEmpty else {
                    throw AIError.noResult
                }
                chat.isCommitting = true
                await onProgress(.submittingEntry)
                let result = await EntryCoordinator.shared(for: store).captureImageBills(
                    batch.bills,
                    origin: .vision,
                    imageFingerprint: attachment?.fingerprint,
                    receiptUri: attachment?.uri,
                    location: captureLocation
                )
                chat.isCommitting = false
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                diagLog(
                    "AssistantSheet",
                    "统一入账返回：posted=\(result.posted.count) review=\(result.review.count) rejected=\(result.rejected.count)",
                    category: .ai
                )
                for item in result.review {
                    if !item.reasons.isEmpty {
                        diagLog(
                            "AssistantSheet",
                            "识图待核对原因：\(item.reasons.joined(separator: "；"))",
                            category: .ai,
                            level: .warn
                        )
                    }
                }

                var consumedPlaceholder = false
                @MainActor func nextAssistantIndex(
                    completionStatus: String = "已完成识别与账单处理",
                    terminalState: ChatMessage.StepsTerminalState = .completed
                ) -> Int {
                    if !consumedPlaceholder,
                       let index = chat.messages.firstIndex(where: { $0.id == placeholderID }) {
                        consumedPlaceholder = true
                        if let lastStep = chat.messages[index].steps.indices.last {
                            chat.messages[index].steps[lastStep].text = completionStatus
                        }
                        chat.messages[index].stepsTerminalState = terminalState
                        return index
                    }
                    let message = ChatMessage(role: .assistant, text: "")
                    chat.messages.append(message)
                    return chat.messages.count - 1
                }

                for receipt in result.posted {
                    let transaction = store.transactions.first { $0.id == receipt.transactionId }
                        ?? receipt.transaction
                    let replayed = result.replayedCommitIDs.contains(receipt.commitID)
                    let status = replayed ? "命中此前记录，未重复写入" : "本次新入账"
                    let text = "\(status)：\(transaction.merchantOrNote) "
                        + "\(transaction.type.displayName) ¥\(Money.display(transaction.amountCents)) · \(transaction.date)"
                    let index = nextAssistantIndex()
                    chat.messages[index].text = text
                    chat.messages[index].createdTxId = receipt.transactionId
                    chat.messages[index].commitID = receipt.commitID
                    chat.messages[index].wasReplayed = replayed
                    chat.messages[index].committedTransactionSnapshot = receipt.transaction
                    chat.messages[index].receiptUri = receipt.transaction.receiptUri ?? attachment?.uri
                }
                for item in result.review {
                    let index = nextAssistantIndex()
                    chat.messages[index].text = "识别到一笔需要核对后入账的账目"
                    chat.messages[index].bill = item.bill
                    chat.messages[index].reviewNotes = item.reasons
                    chat.messages[index].receiptUri = attachment?.uri
                    chat.messages[index].captureLocation = item.location
                    chat.messages[index].captureFingerprint = attachment?.fingerprint
                    chat.messages[index].captureIndex = item.index
                }
                for outcome in result.rejected {
                    let errors = rejectionMessages(outcome)
                    guard !errors.isEmpty else { continue }
                    let index = nextAssistantIndex(
                        completionStatus: "已识别，账单校验未通过",
                        terminalState: .failed
                    )
                    chat.messages[index].text = errors.joined(separator: "；")
                }
                if result.posted.isEmpty && result.review.isEmpty && result.rejected.isEmpty {
                    let index = nextAssistantIndex(
                        completionStatus: "识别完成，未生成可用账目",
                        terminalState: .failed
                    )
                    chat.messages[index].text = "没有生成可用的账目，请换一张更清晰的截图重试。"
                }
            } catch is CancellationError {
                diagLog("AssistantSheet", "图片识别已取消，未提交账目", category: .ai)
                setAssistantText(
                    "已停止识别，没有写入账本。",
                    preferredID: assistantMessageID,
                    stepStatus: "识别已停止",
                    terminalState: .cancelled
                )
            } catch {
                if Task.isCancelled || chat.cancelRequested {
                    diagLog("AssistantSheet", "图片识别已取消，未提交账目", category: .ai)
                    setAssistantText(
                        "已停止识别，没有写入账本。",
                        preferredID: assistantMessageID,
                        stepStatus: "识别已停止",
                        terminalState: .cancelled
                    )
                    return
                }
                diagLog("AssistantSheet", "图片识别失败：\(error.localizedDescription)", category: .ai, level: .error)
                setAssistantText(
                    "没能识别出这张截图：\(error.localizedDescription)",
                    preferredID: assistantMessageID,
                    stepStatus: "识别未完成",
                    terminalState: .failed
                )
            }
        }
    }

    private func setAssistantText(
        _ text: String,
        preferredID: UUID?,
        stepStatus: String? = nil,
        terminalState: ChatMessage.StepsTerminalState? = nil
    ) {
        if let preferredID,
           let index = chat.messages.firstIndex(where: { $0.id == preferredID }) {
            chat.messages[index].text = text
            if let stepStatus,
               let lastStep = chat.messages[index].steps.indices.last {
                chat.messages[index].steps[lastStep].text = stepStatus
            }
            if let terminalState {
                chat.messages[index].stepsTerminalState = terminalState
            }
        } else {
            chat.messages.append(ChatMessage(role: .assistant, text: text))
        }
    }

    private func rejectionMessages(_ outcome: EntrySubmissionOutcome) -> [String] {
        if case .rejected(let errors, _) = outcome {
            return errors
        }
        return []
    }

    private func stopCurrentRequest() {
        guard !isCommitting else { return }
        chat.cancelRequested = true
        chat.cancelPendingConfirmation()
        chat.clearPendingImages()
        activeTask?.cancel()
    }

    // MARK: - 发送 → 受约束助手管线
    private func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        input = ""
        chat.messages.append(ChatMessage(role: .user, text: text))
        startAgentTask(text)
    }

    private func startAgentTask(_ text: String, resumeTaskId: String? = nil) {
        chat.isRunning = true
        chat.isCommitting = false
        chat.cancelRequested = false
        activeTask = Task { @MainActor in
            defer {
                chat.isCommitting = false
                activeTask = nil
                chat.cancelRequested = false
                chat.isRunning = false
            }
            await runAgent(text, resumeTaskId: resumeTaskId)
        }
    }

#if DEBUG
    private func startDebugStreamDemoIfNeeded() {
        guard AssistantStreamDemo.isEnabled,
              !didStartDebugStreamDemo,
              !chat.isRunning,
              activeTask == nil else {
            return
        }
        didStartDebugStreamDemo = true
        chat.isRunning = true
        chat.isCommitting = false
        chat.cancelRequested = false
        activeTask = Task { @MainActor in
            defer {
                chat.isCommitting = false
                activeTask = nil
                chat.cancelRequested = false
                chat.isRunning = false
            }
            await chat.runAssistantStreamDemo(
                delayMilliseconds: AssistantStreamDemo.delayMilliseconds
            )
        }
    }
#endif

    /// 规则优先 → 必要时单次模型理解 → 固定查询/写确认 → 确定性回答。
    /// 一条 assistant 消息上：`steps` = 本次管线步骤，`text` = 最终回答。
    private func runAgent(_ text: String, resumeTaskId: String? = nil) async {
        diagLog("AssistantSheet", "runAgent 入口 text=\(text.prefix(40))", category: .ai)
        DiagnosticLog.shared.flushNow()
        let ledgerStore = store
        let captureLocation: @MainActor () async -> String? = {
            await LocationService.shared.currentPlaceNameIfEnabled(
                ledgerStore.settings.locationEnabled
            )
        }
        let pipeline = AssistantPipeline(settings: store.settings.ai,
                                         thinking: chat.thinkingEnabled,
                                         captureLocation: captureLocation)

        var streamID: UUID? = nil
        var lastCommitWasReplayed = false
        var didMarkDeepThinking = false

        func currentMessageID() -> UUID {
            let id = chat.ensureAssistantResponseSlot(streamID)
            streamID = id
            return id
        }

        pipeline.onStep = { kind, text in
            let messageID = currentMessageID()
            chat.appendAgentStep(to: messageID, kind: kind, text: text)
            if kind == .toolCall {
                if text == "命中幂等记录，未重复入账" {
                    lastCommitWasReplayed = true
                } else if text == "硬校验通过，已自动入账" {
                    lastCommitWasReplayed = false
                }
            }
            if kind == .toolCall, text.contains("add_transaction") {
                chat.isCommitting = true
            } else if kind == .toolResult || kind == .failed || kind == .validationError {
                chat.isCommitting = false
            }
        }
        pipeline.onPartial = { partial in
            let messageID = currentMessageID()
            chat.updateAssistantPartial(partial, for: messageID)
        }
        pipeline.onThinking = { text in
            let messageID = currentMessageID()
            chat.updateAssistantReasoning(text, for: messageID)
            if !didMarkDeepThinking,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                didMarkDeepThinking = true
                chat.updateAssistantStatus("正在深度思考", for: messageID)
            }
        }
        pipeline.confirm = { conf in
            await chat.askConfirmation(conf)
        }
        pipeline.onCommit = { receipt in
            let replayed = lastCommitWasReplayed
            Task { @MainActor in
                let messageID = currentMessageID()
                guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else {
                    return
                }
                chat.messages[index].commitID = receipt.commitID
                chat.messages[index].createdTxId = receipt.transactionId
                chat.messages[index].wasReplayed = replayed
                chat.messages[index].committedTransactionSnapshot = receipt.transaction
                chat.messages[index].receiptIssue = nil
                chat.messages[index].undone = receipt.undoneAt != nil
                chat.isCommitting = false
            }
        }
        pipeline.isCancelled = { chat.cancelRequested || Task.isCancelled }
        chat.cancelRequested = false

        let history = chat.messages.dropLast().suffix(8).compactMap { message -> AssistantConversationTurn? in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return AssistantConversationTurn(
                role: message.role == .user ? .user : .assistant,
                text: text
            )
        }
        let reply = await pipeline.run(
            question: text,
            store: store,
            resumeTaskId: resumeTaskId,
            context: chat.lastQueryContext,
            history: history,
            state: chat.lastAgentState
        )
        // 通用回答、失败或取消不会清空上一轮账本查询上下文：
        // 用户插问一句无关问题后再说“那餐饮呢”，仍能继承最近一次真实查询条件。
        if let nextState = pipeline.agentState {
            chat.lastAgentState = nextState
            if let nextContext = nextState.lastQueryContext {
                chat.lastQueryContext = nextContext
            }
        }
        if let nextContext = pipeline.queryContext {
            chat.lastQueryContext = nextContext
        }
        if let t = pipeline.task {
            chat.recordTask(t)
            TaskRepository.save(t)
            if case .text(let ans) = reply { MemoryManager.recordEpisode(taskId: t.id, question: text, answer: ans) }
            chat.resumableTaskId = isFailure(reply) ? t.id : nil
        }
        let taskCancelled = pipeline.task?.status == .cancelled
        await MainActor.run {
            let messageID = currentMessageID()
            switch reply {
            case .text(let t):
                chat.finalizeAssistantResponse(
                    messageID,
                    text: t,
                    terminalState: taskCancelled ? .cancelled : .completed
                )
            case .failed(let msg):
                chat.finalizeAssistantResponse(
                    messageID,
                    text: "暂时答不上来：\(msg)",
                    terminalState: .failed
                )
            }
        }
    }

    private func confirmBill(messageID: UUID) {
        guard !isSending,
              let messageIndex = chat.messages.firstIndex(where: { $0.id == messageID }),
              !chat.messages[messageIndex].isConfirming,
              let bill = chat.messages[messageIndex].bill else {
            return
        }
        chat.messages[messageIndex].isConfirming = true
        let receiptUri = chat.messages[messageIndex].receiptUri
        let captureLocation = chat.messages[messageIndex].captureLocation
        let captureFingerprint = chat.messages[messageIndex].captureFingerprint
        let captureIndex = chat.messages[messageIndex].captureIndex ?? 0
        chat.isRunning = true
        chat.isCommitting = true
        chat.cancelRequested = false
        activeTask = Task { @MainActor in
            defer {
                if let index = chat.messages.firstIndex(where: { $0.id == messageID }) {
                    chat.messages[index].isConfirming = false
                }
                chat.isCommitting = false
                activeTask = nil
                chat.cancelRequested = false
                chat.isRunning = false
            }
            let result = await EntryCoordinator.shared(for: store).captureImageBills(
                [bill],
                origin: .vision,
                imageFingerprint: captureFingerprint,
                receiptUri: receiptUri,
                reviewed: true,
                startingIndex: captureIndex,
                location: captureLocation
            )
            guard let index = chat.messages.firstIndex(where: { $0.id == messageID }) else {
                return
            }
            if let receipt = result.posted.first {
                chat.messages[index].confirmed = true
                chat.messages[index].createdTxId = receipt.transactionId
                chat.messages[index].commitID = receipt.commitID
                chat.messages[index].wasReplayed = result.replayedCommitIDs.contains(receipt.commitID)
                chat.messages[index].committedTransactionSnapshot = receipt.transaction
                chat.messages[index].receiptIssue = nil
                chat.messages[index].reviewNotes = []
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else if let item = result.review.first {
                chat.messages[index].reviewNotes = item.reasons
            } else {
                let errors = result.rejected.flatMap { outcome -> [String] in
                    if case .rejected(let messages, _) = outcome { return messages }
                    return []
                }
                chat.messages[index].reviewNotes = errors.isEmpty
                    ? ["仍未通过校验，请补全必填项。"]
                    : errors
            }
        }
    }

    private func undoCommit(_ commitID: String) {
        guard !isSending else { return }
        chat.isRunning = true
        chat.isCommitting = true
        chat.cancelRequested = false
        activeTask = Task { @MainActor in
            defer {
                chat.isCommitting = false
                activeTask = nil
                chat.cancelRequested = false
                chat.isRunning = false
            }
            let outcome = await EntryCoordinator.shared(for: store).undo(commitID: commitID)
            switch outcome {
            case .undone, .replayed:
                for index in chat.messages.indices where chat.messages[index].commitID == commitID {
                    chat.messages[index].undone = true
                    chat.messages[index].receiptIssue = nil
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .conflict(let conflict):
                if conflict.reason == .transactionModified {
                    for index in chat.messages.indices where chat.messages[index].commitID == commitID {
                        chat.messages[index].receiptIssue = .transactionModified
                    }
                }
                chat.messages.append(ChatMessage(
                    role: .assistant,
                    text: "没有撤销：\(conflict.message)"
                ))
            case .notFound:
                for index in chat.messages.indices where chat.messages[index].commitID == commitID {
                    chat.messages[index].receiptIssue = .undoRecordUnavailable
                }
                chat.messages.append(ChatMessage(
                    role: .assistant,
                    text: "没有撤销：没有找到这笔自动记账记录，交易可能已被删除。"
                ))
            }
        }
    }

    /// 回复是不是「失败/取消」（→ 可以继续上次任务）
    private func isFailure(_ r: AgentReply) -> Bool {
        if case .failed = r { return true }
        return false
    }

    /// 重新执行未完成任务。新增使用稳定任务幂等键；修改/删除仍需确认后才提交。
    private func resumeLastTask() {
        guard let tid = chat.resumableTaskId, !isSending else { return }
        // 找回原问题（recentTasks 里同 id 的 question）
        let q = chat.recentTasks.first { $0.id == tid }?.question ?? "继续上次的问题"
        chat.resumableTaskId = nil
        startAgentTask(q, resumeTaskId: tid)
    }

}

private enum AssistantScrollAnchor: Hashable {
    case bottom
}

private struct AssistantSuggestion: Identifiable {
    let title: String
    let subtitle: String
    let prompt: String
    var id: String { title }
}

private enum AssistantImageLoadError: LocalizedError {
    case invalidData

    var errorDescription: String? {
        "图片读取失败，请换一张后重试。"
    }
}

private struct ChatBillReviewCard: View {
    @Binding var bill: BillInfo
    let catalog: LedgerCatalog
    let categories: [Category]
    let accounts: [Account]
    let notes: [String]
    let isConfirming: Bool
    let isBusy: Bool
    let receiptImage: UIImage?
    let onConfirm: () -> Void
    let onOpenReceipt: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label("需要核对后入账", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.warning)
            BillCard(
                bill: $bill,
                catalog: catalog,
                categories: categories,
                accounts: accounts,
                notes: notes
            )
            .disabled(isBusy)

            if let receiptImage {
                ChatReceiptPreview(
                    image: receiptImage,
                    title: "账单原图",
                    onOpen: onOpenReceipt
                )
            }

            Button(action: onConfirm) {
                HStack(spacing: Theme.Spacing.s) {
                    if isConfirming {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(isConfirming ? "正在校验并入账…" : "校验并记账")
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(isBusy)
            .accessibilityLabel(isConfirming ? "正在校验并入账" : "校验并记这笔账")
            .accessibilityHint(isBusy && !isConfirming ? "请等待当前任务结束" : "")
        }
        .padding(Theme.Spacing.m)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
    }
}

private struct ChatReceiptPreview: View {
    let image: UIImage
    let title: String
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .background(
                        Color(.secondarySystemFill),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("点按放大查看")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                Color(.tertiarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看\(title)")
        .accessibilityHint("全屏查看，可双指缩放或双击放大")
    }
}
