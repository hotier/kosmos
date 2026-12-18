import SwiftUI

struct QuickAddInboxReviewView: View {
    @Environment(Store.self) private var store

    private let onChanged: () -> Void

    @State private var activeRecordID: String
    @State private var record: QuickAddInboxRecord?
    @State private var loadError: String?
    @State private var didLoadForm = false
    @State private var isSubmitting = false
    @State private var showUndoConfirmation = false
    @State private var actionMessage: String?
    @State private var actionMessageIsError = false

    @State private var amountText = ""
    @State private var type: TxType = .expense
    @State private var dateText = ""
    @State private var bookID = ""
    @State private var categoryID = ""
    @State private var accountID = ""
    @State private var toAccountID = ""
    @State private var merchant = ""
    @State private var productName = ""
    @State private var note = ""
    @State private var tagsText = ""
    @State private var currency = ""

    init(recordID: String, onChanged: @escaping () -> Void = {}) {
        self.onChanged = onChanged
        _activeRecordID = State(initialValue: recordID)
    }

    private var formValidationMessages: [String] {
        var messages: [String] = []
        let trimmedAmount = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedAmount.isEmpty {
            messages.append("请填写金额。")
        } else if EntryAmountParser.positiveCents(fromYuanText: trimmedAmount) == nil {
            messages.append("金额须大于 0，且最多保留两位小数。")
        }

        let trimmedDate = dateText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDate.isEmpty,
           EntryDateParser.parse(trimmedDate, now: Date(), timeZone: .current) == nil {
            messages.append("日期无法识别，请使用“2026-12-16”或“2026-12-16 14:30”等格式。")
        }

        if type == .transfer {
            if toAccountID.isEmpty {
                messages.append("转账需要选择转入账户。")
            } else if !accountID.isEmpty && accountID == toAccountID {
                messages.append("转出账户与转入账户不能相同。")
            }
        }
        return messages
    }

    private var processingIsActive: Bool {
        record?.processingIsActive(
            at: Date(),
            leaseDuration: QuickAddInboxStore.defaultProcessingLeaseDuration
        ) ?? false
    }

    private var formIsLocked: Bool {
        isSubmitting || processingIsActive
    }

    private var availableCategories: [Category] {
        store.categories(of: type)
    }

    private var destinationAccounts: [Account] {
        let sourceAccount = accountID.isEmpty ? nil : store.account(accountID)
        return TransferAccountRules.candidates(
            from: store.accounts,
            excluding: accountID.isEmpty ? nil : accountID,
            matchingCurrencyOf: sourceAccount
        )
    }

    var body: some View {
        List {
            if let loadError {
                Section {
                    ContentUnavailableView(
                        "无法读取请求",
                        systemImage: "exclamationmark.triangle.fill",
                        description: Text(loadError)
                    )
                    .listRowBackground(Color.clear)
                    Button("重新读取") {
                        loadRecord(preserveForm: true)
                    }
                }
            } else if let record {
                actionSection
                statusSection(record)
                if record.status == .committed {
                    committedActionsSection(record)
                } else if record.status == .undone {
                    undoneActionsSection(record)
                } else if record.status == .superseded {
                    supersededSection(record)
                } else {
                    reviewFormSection(record)
                    submitSection
                }
                reasonsSection(record)
                warningsSection(record)
                traceSection(record)
            } else {
                Section {
                    ProgressView("正在读取请求…")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("QuickAdd 核对")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            loadRecord(preserveForm: true)
            onChanged()
        }
        .onAppear {
            loadRecord(preserveForm: true)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    loadRecord(preserveForm: true)
                    onChanged()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isSubmitting)
                .accessibilityLabel("刷新请求状态")
            }
        }
        .confirmationDialog(
            "撤销这笔自动入账？",
            isPresented: $showUndoConfirmation,
            titleVisibility: .visible
        ) {
            Button("撤销入账", role: .destructive) {
                undoCurrentRecord()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅会删除与本次提交回执完全一致的交易；若交易已被手动修改，系统会拒绝误撤销。")
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        if let actionMessage {
            Section {
                Label(
                    actionMessage,
                    systemImage: actionMessageIsError
                        ? "exclamationmark.triangle.fill"
                        : "checkmark.circle.fill"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(actionMessageIsError ? Theme.danger : Theme.income)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func statusSection(_ record: QuickAddInboxRecord) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: record.status.systemImage)
                    .foregroundStyle(record.status.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.status.displayName)
                        .font(.headline)
                        .foregroundStyle(record.status.tint)
                    Text(statusExplanation(record))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            LabeledContent("原始备注", value: QuickAddInboxPresentation.noteText(for: record))
            LabeledContent("原始金额", value: QuickAddInboxPresentation.amountText(for: record))
            LabeledContent("请求类型", value: record.request.type.displayName)
            LabeledContent("来源", value: record.request.origin.displayName)
            LabeledContent("请求 ID") {
                Text(QuickAddInboxPresentation.shortID(record.id))
                    .font(.subheadline.monospaced())
                    .textSelection(.enabled)
            }
            if let receipt = record.receipt {
                LabeledContent("回执金额", value: "¥\(Money.display(receipt.entry.amountCents))")
                LabeledContent(
                    "提交时间",
                    value: QuickAddInboxPresentation.fullTimestampText(receipt.committedAt)
                )
                if let undoneAt = receipt.undoneAt {
                    LabeledContent(
                        "撤销时间",
                        value: QuickAddInboxPresentation.fullTimestampText(undoneAt)
                    )
                }
            }
        } header: {
            Text("当前状态")
        }
    }

    private func committedActionsSection(_ record: QuickAddInboxRecord) -> some View {
        Section {
            if let transaction = liveTransaction(for: record) {
                NavigationLink {
                    TransactionDetailView(tx: transaction, showsDismissButton: false)
                } label: {
                    Label("查看对应交易", systemImage: "list.bullet.rectangle")
                }
            } else {
                Label("账本中已找不到对应交易，无法查看详情。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            }

            Button(role: .destructive) {
                showUndoConfirmation = true
            } label: {
                Label("撤销这笔自动入账", systemImage: "arrow.uturn.backward")
            }
            .disabled(isSubmitting)
        } header: {
            Text("入账操作")
        } footer: {
            Text(
                record.postingWasReplay
                    ? "此请求命中此前入账记录；仍可查看该交易或撤销。"
                    : "撤销会同时更新账本、提交日志与收件箱状态。"
            )
        }
    }

    private func undoneActionsSection(_ record: QuickAddInboxRecord) -> some View {
        Section {
            Label("这个请求对应的自动入账已撤销。", systemImage: "arrow.uturn.backward.circle.fill")
                .foregroundStyle(.secondary)
            if let transaction = liveTransaction(for: record) {
                NavigationLink {
                    TransactionDetailView(tx: transaction, showsDismissButton: false)
                } label: {
                    Label("查看仍保留的交易", systemImage: "list.bullet.rectangle")
                }
            }
        } header: {
            Text("撤销结果")
        } footer: {
            Text("已撤销请求不会因重复点击而自动恢复入账；如需重新记账，请新建一笔。")
        }
    }

    @ViewBuilder
    private func supersededSection(_ record: QuickAddInboxRecord) -> some View {
        if let replacementID = record.supersededBy {
            Section {
                Text("修改字段后，原请求已归档，并创建了新的幂等请求。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                NavigationLink {
                    QuickAddInboxReviewView(recordID: replacementID, onChanged: onChanged)
                } label: {
                    Label(
                        "查看新请求 \(QuickAddInboxPresentation.shortID(replacementID))",
                        systemImage: "doc.on.doc"
                    )
                }
            } header: {
                Text("另存记录")
            }
        }
    }

    private func reviewFormSection(_ record: QuickAddInboxRecord) -> some View {
        Section {
            if processingIsActive {
                Label(
                    "另一个操作正在处理这个请求；处理期间字段暂不可编辑。",
                    systemImage: "hourglass.circle.fill"
                )
                .font(.footnote)
                .foregroundStyle(Theme.warning)
            } else if record.status == .processing {
                Label(
                    "原处理租约已过期，可以点击下方按钮接管重试。",
                    systemImage: "arrow.clockwise.circle"
                )
                .font(.footnote)
                .foregroundStyle(Theme.warning)
            }

            HStack {
                Text("金额")
                Text("¥")
                    .foregroundStyle(Theme.accent)
                TextField("0.00", text: $amountText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .accessibilityLabel("金额（元）")
            }
            .disabled(formIsLocked)

            Picker("类型", selection: $type) {
                Text("支出").tag(TxType.expense)
                Text("收入").tag(TxType.income)
                Text("转账").tag(TxType.transfer)
            }
            .pickerStyle(.segmented)
            .disabled(formIsLocked)

            TextField("日期，如 2026-12-16 14:30", text: $dateText)
                .textInputAutocapitalization(.never)
                .disabled(formIsLocked)
                .accessibilityLabel("交易日期")

            Picker("账本", selection: $bookID) {
                Text("请选择账本").tag("")
                ForEach(store.books) { book in
                    Label(book.name, systemImage: book.icon).tag(book.id)
                }
            }
            .disabled(formIsLocked)

            Picker("分类", selection: $categoryID) {
                Text("自动匹配").tag("")
                ForEach(availableCategories) { category in
                    Label(category.name, systemImage: category.icon).tag(category.id)
                }
            }
            .disabled(formIsLocked)

            Picker(accountPickerTitle, selection: $accountID) {
                Text("请选择账户").tag("")
                ForEach(store.accounts) { account in
                    Label(account.name, systemImage: account.icon).tag(account.id)
                }
            }
            .disabled(formIsLocked)

            if type == .transfer {
                Picker("转入账户", selection: $toAccountID) {
                    Text("请选择转入账户").tag("")
                    ForEach(destinationAccounts) { account in
                        Label(account.name, systemImage: account.icon).tag(account.id)
                    }
                }
                .disabled(formIsLocked)
            }

            TextField("交易方 / 商户", text: $merchant)
                .disabled(formIsLocked)

            TextField("备注（可选）", text: $note, axis: .vertical)
                .lineLimit(1...4)
                .disabled(formIsLocked)

            TextField("商品名（可选）", text: $productName)
                .disabled(formIsLocked)

            TextField("标签（逗号或顿号分隔）", text: $tagsText)
                .disabled(formIsLocked)

            TextField("币种（可选，如 CNY）", text: $currency)
                .textInputAutocapitalization(.characters)
                .disabled(formIsLocked)

            ForEach(Array(formValidationMessages.enumerated()), id: \.offset) { item in
                Label(item.element, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("补全并核对字段")
        } footer: {
            Text("字段留空时会尝试已保存偏好和高一致历史回填；无法唯一确定时会返回原因。修改字段后会另存为新请求，避免复用旧幂等键造成冲突。")
        }
        .onChange(of: type) { _, newType in
            if !store.categories(of: newType).contains(where: { $0.id == categoryID }) {
                categoryID = ""
            }
            if newType != .transfer {
                toAccountID = ""
            } else if accountID.isEmpty {
                toAccountID = validAccountID(store.settings.defaultToAccountId) ?? ""
            }
        }
        .onChange(of: accountID) { _, _ in
            if type == .transfer,
               !toAccountID.isEmpty,
               !destinationAccounts.contains(where: { $0.id == toAccountID }) {
                toAccountID = ""
            }
        }
    }

    private var submitSection: some View {
        Section {
            Button {
                submitCurrentRecord()
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在校验并提交…")
                    } else {
                        Label("核对并提交", systemImage: "checkmark.seal.fill")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(formIsLocked || !formValidationMessages.isEmpty)
        } footer: {
            if processingIsActive {
                Text("请稍后刷新状态；正在处理的请求不会重复提交。")
            } else {
                Text("提交会走统一的校验、自动入账、幂等提交与冲突检测链路。")
            }
        }
    }

    @ViewBuilder
    private func reasonsSection(_ record: QuickAddInboxRecord) -> some View {
        if !record.reasons.isEmpty || record.lastError != nil {
            Section {
                ForEach(Array(record.reasons.enumerated()), id: \.offset) { item in
                    Label(item.element, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let lastError = record.lastError,
                   !record.reasons.contains(lastError) {
                    Label(lastError, systemImage: "exclamationmark.octagon")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text(record.status == .conflict ? "冲突与错误" : "失败或待核对原因")
            }
        }
    }

    @ViewBuilder
    private func warningsSection(_ record: QuickAddInboxRecord) -> some View {
        if !record.warnings.isEmpty {
            Section("提示") {
                ForEach(Array(record.warnings.enumerated()), id: \.offset) { item in
                    Label(item.element, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func traceSection(_ record: QuickAddInboxRecord) -> some View {
        Section {
            DisclosureGroup("请求与回执追踪") {
                traceRow("请求 ID", record.id)
                traceRow("幂等键", record.idempotencyKey)
                traceRow(
                    "创建时间",
                    QuickAddInboxPresentation.fullTimestampText(record.request.createdAt)
                )
                traceRow(
                    "最近更新",
                    QuickAddInboxPresentation.fullTimestampText(record.updatedAt)
                )
                traceRow("尝试次数", "\(record.attempts)")
                if let lastAttemptAt = record.lastAttemptAt {
                    traceRow(
                        "最近尝试",
                        QuickAddInboxPresentation.fullTimestampText(lastAttemptAt)
                    )
                }
                if let receipt = record.receipt {
                    traceRow("提交回执 ID", receipt.commitID)
                    traceRow("交易 ID", receipt.transactionId)
                    traceRow("重放状态", record.postingWasReplay ? "命中此前入账记录" : "本次新入账")
                }
                if let forkedFrom = record.forkedFrom {
                    traceRow("另存来源", forkedFrom)
                }
                if let supersededBy = record.supersededBy {
                    traceRow("替代请求", supersededBy)
                }
            }
        } header: {
            Text("追踪")
        }
    }

    private func traceRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    private var accountPickerTitle: String {
        switch type {
        case .expense: return "付款账户"
        case .income: return "收款账户"
        case .transfer: return "转出账户"
        }
    }

    private func statusExplanation(_ record: QuickAddInboxRecord) -> String {
        switch record.status {
        case .pendingReview:
            return "请求已保存，但字段缺失或有歧义，补全后再明确确认。"
        case .processing:
            return processingIsActive
                ? "另一个操作正在校验并提交这个请求。"
                : "原处理未在租约内完成，当前可重新接管。"
        case .committed:
            return record.postingWasReplay
                ? "命中此前入账记录，本次没有重复写入账本。"
                : "本次新入账，已写入账本并保存提交回执。"
        case .failed:
            return "请求校验或提交失败，内容保存在收件箱，可修改后重试。"
        case .conflict:
            return "已入账内容或提交状态发生变化，需要核对后才能继续。"
        case .undone:
            return "对应的自动入账已经撤销。"
        case .superseded:
            return "这条请求已归档，后续处理请查看新请求。"
        }
    }

    private func liveTransaction(for record: QuickAddInboxRecord) -> Transaction? {
        guard let transactionID = record.receipt?.transactionId else { return nil }
        return store.transactions.first(where: { $0.id == transactionID })
    }

    private func loadRecord(preserveForm: Bool) {
        switch QuickAddInboxStore.shared.loadState() {
        case .corrupted(let path, let detail):
            loadError = "\(detail)\n原文件已保留：\(path)"
            return
        case .loaded(let records):
            guard let latest = records.first(where: { $0.id == activeRecordID }) else {
                loadError = "找不到请求 \(activeRecordID)，它可能已被归档清理。"
                record = nil
                return
            }
            loadError = nil
            let previous = record
            record = latest
            if !preserveForm || !didLoadForm || previous?.id != latest.id {
                populateForm(from: latest)
            }
        }
    }

    private func populateForm(from record: QuickAddInboxRecord) {
        let input = record.explicitInput
        if let cents = input.amountCents {
            amountText = Money.format(cents)
        } else {
            amountText = record.request.amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        type = input.type ?? record.request.type
        if let date = input.date {
            dateText = date.legacyTransactionString()
        } else if let rawDate = input.dateText, !rawDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dateText = rawDate
        } else {
            dateText = Self.defaultDateText()
        }
        bookID = input.bookId ?? store.currentBookId
        categoryID = input.categoryId ?? ""
        accountID = input.accountId ?? defaultAccountID(for: type)
        toAccountID = type == .transfer
            ? (input.toAccountId ?? validAccountID(store.settings.defaultToAccountId) ?? "")
            : ""
        merchant = input.merchant ?? record.request.note
        productName = input.productName ?? ""
        note = input.note ?? record.request.note
        tagsText = input.tags?.joined(separator: "、") ?? ""
        currency = input.currency ?? ""
        didLoadForm = true
    }

    private func makeExplicitInput() -> ExplicitEntryInput {
        var input = ExplicitEntryInput()
        input.amountCents = EntryAmountParser.positiveCents(fromYuanText: amountText)
        input.type = type
        let trimmedDate = dateText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = EntryDateParser.parse(trimmedDate, now: Date(), timeZone: .current) {
            input.date = parsed
        } else if !trimmedDate.isEmpty {
            input.dateText = trimmedDate
        }
        input.bookId = nonEmpty(bookID)
        input.categoryId = nonEmpty(categoryID)
        input.accountId = nonEmpty(accountID)
        input.toAccountId = type == .transfer ? nonEmpty(toAccountID) : nil
        input.merchant = nonEmpty(merchant)
        input.productName = nonEmpty(productName)
        input.note = nonEmpty(note)
        input.tags = parsedTags(tagsText)
        input.currency = nonEmpty(currency)
        return input
    }

    private func submitCurrentRecord() {
        guard !isSubmitting,
              !formIsLocked,
              formValidationMessages.isEmpty,
              let current = record else {
            return
        }
        let input = makeExplicitInput()
        let shouldFork = current.status != .processing && input != current.explicitInput
        let expectedRevision = current.revision
        let recordID = current.id
        let processor = QuickAddInboxProcessor(ledger: store, inbox: .shared)
        isSubmitting = true
        actionMessage = nil

        Task { @MainActor in
            do {
                let result: QuickAddInboxRunResult
                if shouldFork {
                    result = try await processor.forkAndProcess(
                        recordID: recordID,
                        explicitInput: input
                    )
                } else {
                    result = try await processor.processExisting(
                        recordID: recordID,
                        expectedRevision: expectedRevision,
                        explicitInput: input
                    )
                }
                apply(result)
            } catch {
                actionMessage = error.localizedDescription
                actionMessageIsError = true
                if shouldFork,
                   let latest = try? QuickAddInboxStore.shared.record(id: activeRecordID),
                   let replacementID = latest.supersededBy {
                    activeRecordID = replacementID
                }
                loadRecord(preserveForm: true)
            }
            isSubmitting = false
            onChanged()
        }
    }

    private func apply(_ result: QuickAddInboxRunResult) {
        let latest = result.record
        if activeRecordID != latest.id {
            activeRecordID = latest.id
        }
        let previous = record
        record = latest
        if previous?.id != latest.id || latest.status != .processing {
            populateForm(from: latest)
        }

        actionMessageIsError = false
        switch result {
        case .completed(_, let replayed):
            actionMessage = replayed
                ? "命中此前入账记录，本次未重复写入账本。"
                : "本次已入账，提交回执已保存。"
        case .pendingReview(let record):
            actionMessageIsError = true
            actionMessage = record.reasons.first ?? "仍需要补全字段后再确认。"
        case .failed(let record):
            actionMessageIsError = true
            actionMessage = record.lastError ?? record.reasons.first ?? "提交未通过校验。"
        case .conflict(let record):
            actionMessageIsError = true
            actionMessage = record.lastError ?? record.reasons.first ?? "提交发生冲突，请核对后重试。"
        case .busy:
            actionMessageIsError = true
            actionMessage = "另一个操作正在处理这个请求，请稍后刷新。"
        case .stale:
            actionMessageIsError = true
            actionMessage = "请求版本已变化，已保留最新状态，请核对后刷新。"
        case .superseded(let record):
            actionMessageIsError = true
            actionMessage = record.supersededBy.map {
                "当前请求已另存为新请求 \(QuickAddInboxPresentation.shortID($0))。"
            } ?? "当前请求已被其他操作另存。"
        }
    }

    private func undoCurrentRecord() {
        guard !isSubmitting,
              let current = record,
              current.status == .committed else {
            return
        }
        let recordID = current.id
        let processor = QuickAddInboxProcessor(ledger: store, inbox: .shared)
        isSubmitting = true
        actionMessage = nil

        Task { @MainActor in
            do {
                let result = try await processor.undo(recordID: recordID)
                switch result {
                case .undone(let record):
                    self.record = record
                    actionMessage = "已撤销自动入账，账本、提交日志与收件箱状态已同步。"
                    actionMessageIsError = false
                case .failed(let record, let message):
                    self.record = record
                    actionMessage = message
                    actionMessageIsError = true
                }
            } catch {
                actionMessage = error.localizedDescription
                actionMessageIsError = true
                loadRecord(preserveForm: true)
            }
            isSubmitting = false
            onChanged()
        }
    }

    private func defaultAccountID(for type: TxType) -> String {
        switch type {
        case .expense, .income:
            return validAccountID(store.settings.defaultAccountId) ?? ""
        case .transfer:
            return validAccountID(
                store.settings.defaultFromAccountId ?? store.settings.defaultAccountId
            ) ?? ""
        }
    }

    private func validAccountID(_ raw: String?) -> String? {
        guard let raw, store.accounts.contains(where: { $0.id == raw }) else {
            return nil
        }
        return raw
    }

    private func nonEmpty(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func parsedTags(_ raw: String) -> [String]? {
        let separators = CharacterSet(charactersIn: ",，、;；")
        var seen = Set<String>()
        let values = raw
            .components(separatedBy: separators)
            .compactMap { item -> String? in
                let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
                return trimmed
            }
        return values.isEmpty ? nil : values
    }

    private static func defaultDateText() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date())
    }
}
