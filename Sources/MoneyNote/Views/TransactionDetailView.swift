import SwiftUI
import UIKit

// MARK: - 账单详情（可编辑；对齐参考截图）
// 详情页 = 编辑页：点每个字段 → 弹对应的编辑弹窗（sheet）
// 分组：实付金额/分类/备注 → 时间/账户/账本 → 优惠/退款 → 分期/自动记一笔 → 交易方/商品名/标签/地点 → 报销/不计收支/不计预算
struct TransactionDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var inlineEditorHeight: CGFloat = 22

    let tx: Transaction
    var showsDismissButton: Bool = true

    /// 当前弹出的编辑弹窗
    enum ActiveSheet: String, Identifiable {
        case amount, category, dateTime, discount, refund, tags
        case note, account, toAccount, book, installment
        var id: String { rawValue }
    }

    private enum InlineTextField: String, Hashable {
        case merchant, productName, location
    }

    @State private var activeSheet: ActiveSheet?
    @State private var showDeleteConfirm = false
    @State private var editingInlineField: InlineTextField?
    @State private var inlineDraft = ""
    @State private var showInlineError = false
    @State private var imagePreview: ReceiptImagePreviewItem?
    @FocusState private var inlineFocus: InlineTextField?

    private var live: Transaction { store.transactions.first(where: { $0.id == tx.id }) ?? tx }
    private var category: Category? { store.category(live.categoryId) }
    private var account: Account? { store.account(live.accountId) }
    private var toAccount: Account? { store.account(live.toAccountId) }
    private var book: Book? { store.books.first(where: { $0.id == live.bookId }) }

    var body: some View {
        List {
            // 组 1：实付金额 / 分类 / 备注
            Section {
                tapRow("实付金额") {
                    Text("\(live.signPrefix)¥\(Money.grouped(live.amountCents))")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(Theme.amountColor(for: live.type))
                        .monospacedDigit()
                } action: { present(.amount) }

                tapRow("分类") {
                    Text(category?.name ?? "未分类").foregroundStyle(.primary)
                } action: { present(.category) }

                tapRow("备注") {
                    Text(live.note?.isEmpty == false ? live.note! : "添加")
                        .foregroundStyle(live.note?.isEmpty == false ? .primary : .secondary)
                        .lineLimit(2)
                } action: { present(.note) }

                if let uri = live.receiptUri, let img = ReceiptStore.load(uri) {
                    Button {
                        imagePreview = ReceiptImagePreviewItem(
                            image: img,
                            title: "账单截图"
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 72, height: 72)
                                .background(
                                    Color(.secondarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            VStack(alignment: .leading, spacing: 3) {
                                Text("账单截图")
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
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看账单截图")
                    .accessibilityHint("全屏查看，可双指缩放或双击放大")
                }
            }

            // 组 2：时间 / 账户 / 所属账本
            Section {
                tapRow("账单时间") { Text(live.date).foregroundStyle(.primary) } action: { present(.dateTime) }
                tapRow(primaryAccountTitle) {
                    Text(account?.name ?? "—").foregroundStyle(account == nil ? .secondary : .primary)
                } action: { present(.account) }
                if live.type == .transfer {
                    tapRow("转入账户") {
                        Text(toAccount?.name ?? "—")
                            .foregroundStyle(toAccount == nil ? .secondary : .primary)
                    } action: { present(.toAccount) }
                }
                tapRow("所属账本") {
                    Text(book?.name ?? "—").foregroundStyle(.primary)
                } action: { present(.book) }
            }

            // 组 3：优惠 / 退款返现
            Section {
                tapRow(live.discountCents > 0 ? "优惠" : "添加优惠") {
                    Text(live.discountCents > 0 ? "−¥\(Money.grouped(live.discountCents))" : "")
                        .foregroundStyle(live.discountCents > 0 ? Theme.accent : .secondary)
                } action: { present(.discount) }
                tapRow(live.refundCents > 0 ? "退款/返现" : "添加退款/返现") {
                    Text(live.refundCents > 0 ? "+¥\(Money.grouped(live.refundCents))" : "")
                        .foregroundStyle(live.refundCents > 0 ? Theme.income : .secondary)
                } action: { present(.refund) }
            }

            // 组 4：分期 / 自动记一笔
            Section {
                tapRow("分期") {
                    Text(live.installmentMonths.map { "分 \($0) 个月" } ?? "这笔账分几个月算")
                        .foregroundStyle(live.installmentMonths == nil ? .secondary : .primary)
                } action: { present(.installment) }

                row("自动记一笔") {
                    Text(live.recurringRuleId == nil ? "未关联" : "已关联周期规则")
                        .foregroundStyle(.secondary)
                }
            }

            // 组 5：交易方（=商户） / 商品名 / 标签 / 记录地点
            Section {
                inlineTextRow(
                    field: .merchant,
                    title: "交易方",
                    value: live.merchant,
                    placeholder: "商户名"
                )

                inlineTextRow(
                    field: .productName,
                    title: "商品名",
                    value: live.productName ?? "",
                    placeholder: "商品名（可选）"
                )

                tapRow("标签") {
                    Text(live.tags.isEmpty ? "添加" : live.tags.joined(separator: "、"))
                        .foregroundStyle(live.tags.isEmpty ? .secondary : .primary)
                } action: { present(.tags) }

                inlineTextRow(
                    field: .location,
                    title: "记录地点",
                    value: live.location ?? "",
                    placeholder: "记录地点"
                )
            }

            // 组 6：三个开关
            Section {
                Toggle("是否报销", isOn: bind(\.isReimbursable))
                Toggle("不计收支", isOn: bind(\.excludeFromIncome))
                Toggle("不计预算", isOn: bind(\.excludeFromBudget))
            }
        }
        .listStyle(.insetGrouped)
        .persistenceStatusBanner()
        .navigationTitle("账单详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDismissButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        if finishInlineEdit() {
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("关闭")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("删除这笔记录")
            }
        }
        .confirmationDialog("删除这笔记录？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                store.delete(live.id)
                dismiss()
            }
        }
        .sheet(item: $activeSheet) { sheet in
            presentedSheet(sheet)
        }
        .fullScreenCover(item: $imagePreview) { item in
            ReceiptImageViewer(item: item)
        }
        .alert("交易方不能为空", isPresented: $showInlineError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请重新填写交易方后再保存。")
        }
        .onChange(of: inlineFocus) { oldValue, newValue in
            guard let editing = editingInlineField,
                  oldValue == editing,
                  newValue != editing else { return }
            _ = finishInlineEdit()
        }
        .onDisappear {
            _ = finishInlineEdit()
        }
    }

    @ViewBuilder
    private func presentedSheet(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .dateTime:
            sheetContent(sheet)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        case .category, .tags, .account, .toAccount, .book:
            sheetContent(sheet)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        case .amount, .discount, .refund, .installment, .note:
            if dynamicTypeSize >= .xLarge {
                sheetContent(sheet)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            } else {
                sheetContent(sheet)
                    .presentationDetents([
                        .height(compactSheetHeight(for: sheet)),
                        .large,
                    ])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private func compactSheetHeight(for sheet: ActiveSheet) -> CGFloat {
        switch sheet {
        case .amount:
            return 380
        case .discount:
            return 400
        case .refund:
            return 420
        case .installment:
            return 250
        case .note:
            return 260
        default:
            return 360
        }
    }

    // MARK: - 各字段对应弹窗
    @ViewBuilder
    private func sheetContent(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .amount:
            AmountDetailSheet(tx: live) { store.update($0) }
        case .category:
            CategoryPickerSheet(tx: live) { store.update($0) }
        case .dateTime:
            DateTimeSheet(tx: live) { store.update($0) }
        case .discount:
            DiscountSheet(tx: live) { store.update($0) }
        case .refund:
            RefundSheet(tx: live) { store.update($0) }
        case .tags:
            TagPickerSheet(tx: live) { store.update($0) }
        case .installment:
            InstallmentSheet(tx: live) { store.update($0) }
        case .note:
            SimpleFieldSheet(title: "备注", placeholder: "备注（可选）", initial: live.note ?? "") { v in
                var t = live; t.note = v.isEmpty ? nil : v; store.update(t)
            }
        case .account:
            AccountPickerSheet(
                tx: live,
                purpose: live.type == .transfer ? .transferSource : .primary
            ) { store.update($0) }
        case .toAccount:
            AccountPickerSheet(tx: live, purpose: .transferDestination) { store.update($0) }
        case .book:
            BookPickerSheet(tx: live) { store.update($0) }
        }
    }

    // 行样式：左灰 label、右值；进入其他编辑页时显示 chevron。
    private func tapRow<Content: View>(
        _ title: String,
        showsDisclosure: Bool = true,
        @ViewBuilder content: () -> Content,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                content()
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
                if showsDisclosure {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(showsDisclosure ? "" : "点按直接编辑")
    }

    @ViewBuilder
    private func inlineTextRow(
        field: InlineTextField,
        title: String,
        value: String,
        placeholder: String
    ) -> some View {
        if editingInlineField == field {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(.secondary)
                TextField(placeholder, text: $inlineDraft)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                    .submitLabel(.done)
                    .focused($inlineFocus, equals: field)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: inlineEditorHeight,
                        maxHeight: inlineEditorHeight,
                        alignment: .trailing
                    )
                    .onSubmit {
                        _ = finishInlineEdit()
                    }
                    .accessibilityLabel(title)
            }
            .frame(minHeight: inlineEditorHeight)
        } else {
            let hasValue = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            tapRow(title, showsDisclosure: false) {
                Text(hasValue ? value : "添加")
                    .foregroundStyle(hasValue ? .primary : .secondary)
            } action: {
                beginInlineEdit(field, initial: value)
            }
        }
    }

    private func beginInlineEdit(_ field: InlineTextField, initial: String) {
        guard finishInlineEdit() else { return }
        editingInlineField = field
        inlineDraft = initial
        Task { @MainActor in
            await Task.yield()
            guard editingInlineField == field else { return }
            inlineFocus = field
        }
    }

    @discardableResult
    private func finishInlineEdit() -> Bool {
        guard !showInlineError else { return false }
        guard let field = editingInlineField else { return true }
        let cleaned = inlineDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        if field == .merchant, cleaned.isEmpty {
            editingInlineField = nil
            inlineFocus = nil
            showInlineError = true
            return false
        }

        var updated = live
        var changed = false
        switch field {
        case .merchant:
            changed = updated.merchant != cleaned
            updated.merchant = cleaned
        case .productName:
            let value: String? = cleaned.isEmpty ? nil : cleaned
            changed = updated.productName != value
            updated.productName = value
        case .location:
            let value: String? = cleaned.isEmpty ? nil : cleaned
            changed = updated.location != value
            updated.location = value
        }

        if changed {
            store.update(updated)
        }
        editingInlineField = nil
        inlineFocus = nil
        return true
    }

    private func present(_ sheet: ActiveSheet) {
        guard finishInlineEdit() else { return }
        activeSheet = sheet
    }

    // 纯展示行（不可点）
    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            content()
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    // 布尔字段绑定：set 里写回 store
    private func bind(_ keyPath: WritableKeyPath<Transaction, Bool>) -> Binding<Bool> {
        Binding(
            get: { live[keyPath: keyPath] },
            set: { v in
                guard finishInlineEdit() else { return }
                var t = live
                t[keyPath: keyPath] = v
                store.update(t)
            }
        )
    }

    private var primaryAccountTitle: String {
        switch live.type {
        case .expense: return "付款账户"
        case .income: return "收款账户"
        case .transfer: return "转出账户"
        }
    }
}

#Preview {
    NavigationStack {
        TransactionDetailView(tx: Transaction(amountCents: 2158, type: .expense, categoryId: "exp_food", merchant: "野巷锅锅香·砂锅炸鸡", date: "2026-11-17 11:16"))
            .environment(Store())
    }
}
