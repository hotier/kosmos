import SwiftUI
import PhotosUI
import UIKit

// MARK: - 截图记账
/// idle 选图 → loading 识别 → confirm 单笔核对入账 / error 重试。
struct ScanView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// 进入时的动作（来自首页「+」菜单）：直接开相机 / 直接开相册；.none = 停在 idle
    enum Entry { case none, camera, album }
    var entry: Entry = .none
    /// 写入账本期间通知父层锁定返回入口；默认空实现，兼容现有调用。
    var onWriteLockChange: (Bool) -> Void = { _ in }

    @State private var pickerItem: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var phase: Phase = .idle
    @State private var bills: [BillInfo] = []
    @State private var pendingIndices: [Int] = []
    @State private var reviewMessages: [Int: [String]] = [:]
    @State private var receiptUri: String?
    @State private var imageFingerprint: String?
    @State private var captureLocation: String?
    @State private var autoPosted: [EntryCommitReceipt] = []
    @State private var replayedCommitIDs: Set<String> = []
    @State private var rejectedMessages: [String] = []
    @State private var undoneCommitIDs: Set<String> = []
    @State private var undoingCommitIDs: Set<String> = []
    @State private var undoMessage: String?
    @State private var isSaving = false
    @State private var isCommitting = false
    @State private var errorMsg = ""
    @State private var showCamera = false
    @State private var showCameraDenied = false
    @State private var showAlbumPicker = false
    @State private var didEnter = false
    @State private var extractionTask: Task<Void, Never>?
    @State private var saveTask: Task<Void, Never>?

    enum Phase { case idle, loading, confirm, completed, error }

    private var isWriteLocked: Bool {
        isSaving || isCommitting
    }

    var body: some View {
        Form {
            switch phase {
            case .idle:
                Section { idleView }
            case .loading:
                Section { loadingView }
            case .confirm:
                confirmView
            case .completed:
                completedView
            case .error:
                Section { errorView }
            }
        }
        .disabled(isWriteLocked)
        .navigationTitle("截图记账")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if phase == .confirm {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveAll()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("确认记 \(bills.count) 笔")
                        }
                    }
                        .fontWeight(.semibold)
                        .disabled(bills.isEmpty || isWriteLocked)
                        .accessibilityLabel(isSaving ? "正在记入账本" : "确认记 \(bills.count) 笔")
                }
            }
        }
        .toolbar(isWriteLocked ? Visibility.hidden : Visibility.visible, for: .navigationBar)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            startPickerExtraction(item)
        }
        .photosPicker(isPresented: $showAlbumPicker, selection: $pickerItem, matching: .images)
        .onAppear {
            guard !didEnter else { return }
            didEnter = true
            switch entry {
            case .camera:
                if UIImagePickerController.isSourceTypeAvailable(.camera) { showCamera = true }
            case .album:
                showAlbumPicker = true
            case .none:
                break
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                showCamera = false
                if let image { extractFromUIImage(image) }
            } onCancel: {
                showCamera = false
            }
            .ignoresSafeArea()
        }
        .alert("无法使用相机", isPresented: $showCameraDenied) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请到 系统设置 → MoneyNote 开启相机权限，或改用「选择相册」。")
        }
        .overlay {
            if isWriteLocked {
                ZStack {
                    Color.black.opacity(0.08)
                        .ignoresSafeArea()
                    ProgressView("正在校验并写入账本…")
                        .padding(.horizontal, Theme.Spacing.l)
                        .padding(.vertical, Theme.Spacing.m)
                        .background(.regularMaterial, in: RoundedRectangle(
                            cornerRadius: Theme.Radius.card,
                            style: .continuous
                        ))
                }
                .transition(.opacity)
            }
        }
        .interactiveDismissDisabled(isWriteLocked)
        .onChange(of: isWriteLocked, initial: true) { _, locked in
            onWriteLockChange(locked)
        }
        .onDisappear {
            onWriteLockChange(false)
            if !isWriteLocked {
                extractionTask?.cancel()
            }
        }
    }

    // MARK: - idle
    private var idleView: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "doc.text.viewfinder")
                .font(.largeTitle)
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("拍一张消费截图，帮你记")
                .font(.headline)
            Text("拍照、账单、小票、付款截图都行。一张图只记 1 笔，多笔订单会合并最终金额。校验通过会自动入账；只有歧义、冲突或可能重复时才需要你核对。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            // 拍照（相机可用时）
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    showCamera = true
                } label: {
                    Label("拍照", systemImage: "camera.fill")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("拍照")
            }

            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label("从相册选择截图", systemImage: "photo.on.rectangle")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("从相册选择截图")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.l)
    }

    // MARK: - loading
    private var loadingView: some View {
        VStack(spacing: Theme.Spacing.m) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                    .accessibilityLabel("待识别的票据截图")
            }
            ProgressView("正在识别这张截图…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.l)
        }
    }

    // MARK: - error
    private var errorView: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(errorMsg)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if image != nil {
                Button("重试这张图") { retryCurrentImage() }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                    .accessibilityLabel("重试这张图片")
                Button("重新选择") { resetToIdle() }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .accessibilityLabel("重新选择图片")
            } else {
                Button("重新选择") { resetToIdle() }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                    .accessibilityLabel("重新选择图片")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.l)
    }

    // MARK: - confirm（单笔可编辑）
    @ViewBuilder private var confirmView: some View {
        if !reviewMessages.isEmpty {
            Section {
                Label(
                    "尚有 \(reviewMessages.count) 笔账目未入账，请按各卡提示修正后再确认。",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.footnote)
                .foregroundStyle(Theme.warning)
            }
        }
        if let image {
            Section {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 160)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                    .listRowInsets(EdgeInsets())
                    .accessibilityLabel("已识别的票据截图")
            }
        }
        Section {
            ForEach(bills.indices, id: \.self) { i in
                let originalIndex = i < pendingIndices.count ? pendingIndices[i] : i
                BillCard(
                    bill: $bills[i],
                    catalog: store.entryCatalog,
                    categories: store.categories,
                    accounts: store.accounts,
                    notes: reviewMessages[originalIndex] ?? []
                )
                .id(originalIndex)
            }
            .onDelete { indexSet in
                let originalIndices = bills.indices.map {
                    $0 < pendingIndices.count ? pendingIndices[$0] : $0
                }
                let removedSet = Set(indexSet)
                let removedIndices = indexSet.compactMap {
                    $0 < originalIndices.count ? originalIndices[$0] : nil
                }
                let remainingIndices = originalIndices.enumerated().compactMap { offset, originalIndex in
                    removedSet.contains(offset) ? nil : originalIndex
                }
                bills.remove(atOffsets: indexSet)
                pendingIndices = remainingIndices
                for index in removedIndices {
                    reviewMessages.removeValue(forKey: index)
                }
            }
        } header: {
            Text(autoPosted.isEmpty ? "识别完成，请核对" : "\(postedCountDescription)，其余请核对")
        } footer: {
            Text("请补全或选择有歧义的分类、账户；确认后会再次校验并幂等提交。")
        }

        if !autoPosted.isEmpty {
            Section(postedSectionTitle) {
                postedReceiptRows
            }
        }

        if !rejectedMessages.isEmpty {
            Section("未入账项") {
                ForEach(rejectedMessages, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                }
            }
        }
    }

    // MARK: - 自动入账结果
    @ViewBuilder private var completedView: some View {
        Section {
            VStack(spacing: Theme.Spacing.s) {
                Image(
                    systemName: completedStatusSymbol
                )
                    .font(.largeTitle)
                    .foregroundStyle(completedStatusColor)
                Text(
                    completedPostedTitle
                )
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(
                    completedPostedDetail
                )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.m)
        }

        Section {
            postedReceiptRows
            if let undoMessage {
                Label(undoMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
            }
        }

        if !rejectedMessages.isEmpty {
            Section("未入账项") {
                ForEach(rejectedMessages, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                }
            }
        }

        Section {
            Button("完成") { dismiss() }
                .frame(maxWidth: .infinity)
                .fontWeight(.semibold)
        }
    }

    @ViewBuilder private var postedReceiptRows: some View {
        ForEach(autoPosted, id: \.commitID) { receipt in
            let tx = store.transactions.first { $0.id == receipt.transactionId }
                ?? receipt.transaction
            let undone = undoneCommitIDs.contains(receipt.commitID)
            let undoing = undoingCommitIDs.contains(receipt.commitID)
            let replayed = replayedCommitIDs.contains(receipt.commitID)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tx.merchantOrNote.isEmpty ? "未命名商户" : tx.merchantOrNote)
                        .font(.subheadline.weight(.medium))
                    Text(replayed ? "命中此前记录 · 未重复写入" : "本次新入账")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(replayed ? Theme.accent : Theme.income)
                        .accessibilityLabel(
                            replayed ? "命中此前记录，未重复写入" : "本次新入账"
                        )
                    Text(
                        [tx.type.displayName, tx.date, tx.location]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(verbatim: "¥\(Money.display(tx.amountCents))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Button {
                        undo(receipt.commitID)
                    } label: {
                        if undoing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(undone ? "已撤销" : "撤销")
                        }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                    .disabled(undone || undoing)
                    .accessibilityLabel(undone ? "已撤销" : (undoing ? "正在撤销" : "撤销这笔记录"))
                }
            }
        }
    }

    private var newlyPostedCount: Int {
        autoPosted.filter { !replayedCommitIDs.contains($0.commitID) }.count
    }

    private var replayedPostedCount: Int {
        autoPosted.filter { replayedCommitIDs.contains($0.commitID) }.count
    }

    private var postedCountDescription: String {
        switch (newlyPostedCount > 0, replayedPostedCount > 0) {
        case (true, true):
            return "本次新入账 \(newlyPostedCount) 笔，命中此前记录 \(replayedPostedCount) 笔"
        case (true, false):
            return "本次新入账 \(newlyPostedCount) 笔"
        case (false, true):
            return "命中此前记录 \(replayedPostedCount) 笔，未重复写入"
        case (false, false):
            return "没有自动入账项"
        }
    }

    private var postedSectionTitle: String {
        switch (newlyPostedCount > 0, replayedPostedCount > 0) {
        case (true, false):
            return "本次新入账"
        case (false, true):
            return "命中此前记录"
        default:
            return "入账结果"
        }
    }

    private var completedStatusSymbol: String {
        guard rejectedMessages.isEmpty else { return "exclamationmark.circle.fill" }
        return newlyPostedCount == 0 && replayedPostedCount > 0
            ? "clock.arrow.circlepath"
            : "checkmark.circle.fill"
    }

    private var completedStatusColor: Color {
        guard rejectedMessages.isEmpty else { return Theme.warning }
        return newlyPostedCount == 0 && replayedPostedCount > 0 ? Theme.accent : Theme.income
    }

    private var completedPostedTitle: String {
        guard !autoPosted.isEmpty else {
            return rejectedMessages.isEmpty
                ? "已自动记账 0 笔"
                : "已入账 0 笔，仍有问题需要处理"
        }
        return rejectedMessages.isEmpty
            ? postedCountDescription
            : "\(postedCountDescription)，仍有问题需要处理"
    }

    private var completedPostedDetail: String {
        guard !autoPosted.isEmpty else {
            return rejectedMessages.isEmpty
                ? "没有需要处理的账目。"
                : "未入账原因见下方。"
        }
        if rejectedMessages.isEmpty {
            if newlyPostedCount == 0 {
                return "以下为原有账目，未重复写入；仍可查看或撤销。"
            }
            if replayedPostedCount > 0 {
                return "新入账与原有账目均在下方，重放项未重复写入；仍可查看或撤销。"
            }
            return "账目已写入账本，可在下方查看并撤销本次误识别。"
        }
        return replayedPostedCount > 0
            ? "新入账及原有账目均可查看或撤销；未入账原因见下方。"
            : "已入账的账目可以撤销；未入账原因见下方。"
    }

    // MARK: - 识别流程
    private func startPickerExtraction(_ item: PhotosPickerItem) {
        extractionTask?.cancel()
        extractionTask = Task { @MainActor in
            await loadAndExtract(item)
            extractionTask = nil
        }
    }

    private func loadAndExtract(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let loaded = UIImage(data: data) else {
            fail("图片读取失败，请重试")
            return
        }
        guard !Task.isCancelled else { return }
        await runExtract(on: loaded)
    }

    /// 相机拍照后从 UIImage 直接识别
    private func extractFromUIImage(_ uiImage: UIImage) {
        startExtraction(uiImage)
    }

    private func startExtraction(_ image: UIImage) {
        extractionTask?.cancel()
        extractionTask = Task { @MainActor in
            await runExtract(on: image)
            extractionTask = nil
        }
    }

    /// 相册 / 相机共用：识别 → 回填
    private func runExtract(on loaded: UIImage) async {
        image = loaded
        rejectedMessages = []
        errorMsg = ""
        let attachment = ReceiptStore.saveWithFingerprint(loaded)
        receiptUri = attachment?.uri
        imageFingerprint = attachment?.fingerprint
        captureLocation = nil
        withAnimation { phase = .loading }
        let start = Date()
        do {
            try Task.checkCancellation()
            let extractor = AIExtractor(settings: store.settings.ai, categories: store.categories)
            async let automaticLocation = LocationService.shared.currentPlaceNameIfEnabled(
                store.settings.locationEnabled
            )
            let batch = try await extractor.extractBatch(image: loaded)
            let resolvedLocation = await automaticLocation
            try Task.checkCancellation()
            let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
            diagLog("ScanView", "识别完成 用时=\(elapsed)s 笔数=\(batch.bills.count) 引擎=\(batch.engine.rawValue)", category: .ai)
            for (i, b) in batch.bills.enumerated() {
                diagLog("ScanView", "#\(i) amount=\(b.amount ?? 0) merchant=\(b.merchant ?? "-") product=\(b.productName ?? "-") cat=\(b.category ?? "-") type=\(b.type.rawValue) time=\(b.time ?? "-") conf=\(b.confidence)", category: .ai)
            }
            guard !batch.bills.isEmpty else {
                fail("没识别到账单，换个更清晰的截图试试")
                return
            }
            isCommitting = true
            captureLocation = resolvedLocation
            let result = await EntryCoordinator.shared(for: store).captureImageBills(
                batch.bills,
                origin: .scan,
                imageFingerprint: imageFingerprint,
                receiptUri: receiptUri,
                location: resolvedLocation
            )
            isCommitting = false
            autoPosted = result.posted
            replayedCommitIDs = result.replayedCommitIDs
            rejectedMessages = result.rejected.flatMap { outcome -> [String] in
                if case .rejected(let errors, _) = outcome { return errors }
                return []
            }
            if result.review.isEmpty {
                if result.posted.isEmpty {
                    fail(
                        rejectedMessages.isEmpty
                            ? "没有生成可入账的账目，请重试。"
                            : rejectedMessages.joined(separator: "\n")
                    )
                    return
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation { phase = .completed }
            } else {
                captureLocation = result.review.first?.location ?? captureLocation
                bills = result.review.map(\.bill)
                pendingIndices = result.review.map(\.index)
                reviewMessages = Dictionary(
                    uniqueKeysWithValues: result.review.map { ($0.index, $0.reasons) }
                )
                withAnimation { phase = .confirm }
            }
        } catch is CancellationError {
            diagLog("ScanView", "识别已取消，未提交账目", category: .ai)
        } catch {
            if Task.isCancelled {
                diagLog("ScanView", "识别已取消，未提交账目", category: .ai)
                return
            }
            let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
            diagLog("ScanView", "识别失败 用时=\(elapsed)s error=\(error.localizedDescription)", category: .ai, level: .error)
            fail(error.localizedDescription)
        }
    }

    private func fail(_ message: String) {
        errorMsg = message
        withAnimation { phase = .error }
    }

    private func resetToIdle() {
        pickerItem = nil
        image = nil
        bills = []
        pendingIndices = []
        reviewMessages = [:]
        receiptUri = nil
        imageFingerprint = nil
        captureLocation = nil
        autoPosted = []
        replayedCommitIDs = []
        rejectedMessages = []
        undoneCommitIDs = []
        undoingCommitIDs = []
        undoMessage = nil
        errorMsg = ""
        withAnimation { phase = .idle }
    }

    private func retryCurrentImage() {
        guard let image else {
            resetToIdle()
            return
        }
        startExtraction(image)
    }

    // MARK: - 入账
    private func saveAll() {
        guard phase == .confirm, !bills.isEmpty, !isWriteLocked else { return }
        isSaving = true
        let pendingBills = bills
        let pendingOriginalIndices = pendingIndices
        let postedBeforeSave = autoPosted
        let replayedBeforeSave = replayedCommitIDs
        let currentFingerprint = imageFingerprint
        let currentReceiptUri = receiptUri
        let currentLocation = captureLocation
        saveTask = Task { @MainActor in
            let coordinator = EntryCoordinator.shared(for: store)
            var committed = postedBeforeSave
            var replayed = replayedBeforeSave
            var remainingBills: [BillInfo] = []
            var remainingIndices: [Int] = []
            var remainingMessages: [Int: [String]] = [:]

            for (offset, bill) in pendingBills.enumerated() {
                let index = offset < pendingOriginalIndices.count ? pendingOriginalIndices[offset] : offset
                let result = await coordinator.captureImageBills(
                    [bill],
                    origin: .scan,
                    imageFingerprint: currentFingerprint,
                    receiptUri: currentReceiptUri,
                    reviewed: true,
                    startingIndex: index,
                    location: currentLocation
                )
                if let receipt = result.posted.first {
                    committed.append(receipt)
                    if result.replayedCommitIDs.contains(receipt.commitID) {
                        replayed.insert(receipt.commitID)
                    }
                    continue
                }
                remainingBills.append(bill)
                remainingIndices.append(index)
                if let item = result.review.first {
                    remainingMessages[index] = item.reasons
                } else {
                    let errors = result.rejected.flatMap { outcome -> [String] in
                        if case .rejected(let messages, _) = outcome { return messages }
                        return []
                    }
                    remainingMessages[index] = errors.isEmpty ? ["账目仍未通过校验，请补全字段。"] : errors
                }
            }

            isSaving = false
            saveTask = nil
            autoPosted = committed
            replayedCommitIDs = replayed
            bills = remainingBills
            pendingIndices = remainingIndices
            reviewMessages = remainingMessages
            if remainingBills.isEmpty {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation { phase = .completed }
            }
        }
    }

    private func undo(_ commitID: String) {
        guard !undoneCommitIDs.contains(commitID), !undoingCommitIDs.contains(commitID) else { return }
        undoingCommitIDs.insert(commitID)
        undoMessage = nil
        Task { @MainActor in
            let outcome = await EntryCoordinator.shared(for: store).undo(commitID: commitID)
            undoingCommitIDs.remove(commitID)
            guard outcome.receipt != nil else {
                switch outcome {
                case .conflict(let conflict):
                    undoMessage = conflict.message
                case .notFound:
                    undoMessage = "没有找到这笔自动记账记录，可能已被删除。"
                case .undone, .replayed:
                    undoMessage = "撤销没有完成。"
                }
                return
            }
            undoneCommitIDs.insert(commitID)
            undoMessage = nil
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

// MARK: - 单笔账单可编辑卡片
/// 金额 / 商户 / 分类 / 日期均可编辑；通过 @Binding 回写 BillInfo。
struct BillCard: View {
    @Binding var bill: BillInfo
    let catalog: LedgerCatalog
    let categories: [Category]
    let accounts: [Account]
    var notes: [String] = []

    @State private var amountText = ""
    @State private var merchantText = ""
    @State private var productText = ""
    @State private var loaded = false

    private var typeCategories: [Category] {
        let target: TxType = bill.type == .income ? .income : (bill.type == .transfer ? .transfer : .expense)
        return categories.filter { $0.type == target }
    }

    private var currentCategoryName: String {
        if let hint = bill.category, typeCategories.contains(where: { $0.name == hint }) {
            return hint
        }
        return ""
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: { Self.isoParser.date(from: bill.time ?? "") ?? Date() },
            set: { value in
                let formatted = Self.isoParser.string(from: value)
                guard bill.time != formatted else { return }
                var updated = bill
                updated.time = formatted
                updated.markUserEdit(.date)
                bill = updated
            }
        )
    }

    private var sourceAccountHint: String? {
        if let fromAccount = bill.fromAccount,
           !fromAccount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fromAccount
        }
        return bill.account
    }

    private var fromAccountBinding: Binding<String?> {
        Binding(
            get: { sourceAccountHint },
            set: { value in
                guard sourceAccountHint != value else { return }
                var updated = bill
                updated.fromAccount = value
                updated.account = value
                updated.markUserEdit(.account)
                bill = updated
            }
        )
    }

    private var accountBinding: Binding<String?> {
        Binding(
            get: { bill.account },
            set: { value in
                guard bill.account != value else { return }
                var updated = bill
                updated.account = value
                updated.markUserEdit(.account)
                bill = updated
            }
        )
    }

    private var destinationAccountBinding: Binding<String?> {
        Binding(
            get: { bill.toAccount },
            set: { value in
                guard bill.toAccount != value else { return }
                var updated = bill
                updated.toAccount = value
                updated.markUserEdit(.toAccount)
                bill = updated
            }
        )
    }

    private var evidenceDraft: TransactionDraft {
        let extraction = CaptureExtraction(bill: bill, source: .vision)
        return DraftComposer().compose(
            extraction: extraction,
            catalog: catalog,
            now: Date()
        )
    }

    private var sourceAccount: Account? {
        TransferAccountRules.account(matching: sourceAccountHint, in: accounts)
    }

    private var destinationAccount: Account? {
        TransferAccountRules.account(matching: bill.toAccount, in: accounts)
    }

    private var sourceCandidates: [Account] {
        guard bill.type == .transfer else { return accounts }
        return TransferAccountRules.candidates(
            from: accounts,
            excluding: destinationAccount?.id,
            matchingCurrencyOf: destinationAccount
        )
    }

    private var destinationCandidates: [Account] {
        TransferAccountRules.candidates(
            from: accounts,
            excluding: sourceAccount?.id,
            matchingCurrencyOf: sourceAccount
        )
    }

    private var sourceFilterHint: String? {
        guard bill.type == .transfer, !sourceCandidates.isEmpty else { return nil }
        return "仅显示与转入账户同币种、且不是同一账户的候选。"
    }

    private var destinationFilterHint: String? {
        guard !destinationCandidates.isEmpty else { return nil }
        return "仅显示与转出账户同币种、且不是同一账户的候选。"
    }

    private var sourceEmptyMessage: String? {
        guard sourceCandidates.isEmpty else { return nil }
        guard accounts.isEmpty == false else { return "没有可用账户，请先到资产页添加账户。" }
        guard bill.type == .transfer else { return nil }
        guard let destinationAccount else { return "暂无可用的转出账户。" }
        let currency = TransferAccountRules.currencyLabel(destinationAccount.currency)
        return "没有与转入账户「\(destinationAccount.name)」（\(currency)）同币种的其他账户。"
    }

    private var destinationEmptyMessage: String? {
        guard destinationCandidates.isEmpty else { return nil }
        guard accounts.isEmpty == false else { return "没有可用账户，请先到资产页添加账户。" }
        guard let sourceAccount else { return "暂无可用的转入账户。" }
        let currency = TransferAccountRules.currencyLabel(sourceAccount.currency)
        return "没有与转出账户「\(sourceAccount.name)」（\(currency)）同币种的其他账户。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(notes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
                    }
                }
            }
            HStack {
                Label(bill.type.displayName, systemImage: bill.type.symbolName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.color(for: bill.type))
                Spacer()
                Text("置信 \(Int(bill.confidence * 100))%")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            // 金额
            HStack(spacing: Theme.Spacing.xs) {
                Text("¥")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Theme.accent)
                TextField("金额", text: $amountText)
                    .keyboardType(.decimalPad)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .onChange(of: amountText) { _, v in
                        let cents = EntryAmountParser.positiveCents(fromYuanText: v)
                        let currentCents = bill.amount.map { Int((abs($0) * 100).rounded()) }
                        guard cents != currentCents else { return }
                        var updated = bill
                        if let cents {
                            let yuan = Double(cents) / 100
                            updated.amount = updated.type == .expense ? -yuan : yuan
                        } else {
                            updated.amount = nil
                        }
                        updated.markUserEdit(.amount)
                        bill = updated
                    }
                    .accessibilityLabel("金额")
            }
            .frame(minHeight: 44)

            // 交易方（必填）
            HStack {
                Text("交易方")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("交易方（必填）", text: $merchantText)
                    .multilineTextAlignment(.trailing)
                    .onChange(of: merchantText) { _, v in
                        let value = v.isEmpty ? nil : v
                        guard bill.merchant != value else { return }
                        var updated = bill
                        updated.merchant = value
                        updated.markUserEdit(.merchant)
                        bill = updated
                    }
                    .accessibilityLabel("交易方")
            }
            .frame(minHeight: 44)

            // 商品名（可选）
            HStack {
                Text("商品名")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("商品名（可选）", text: $productText)
                    .multilineTextAlignment(.trailing)
                    .onChange(of: productText) { _, v in
                        let value = v.isEmpty ? nil : v
                        guard bill.productName != value else { return }
                        var updated = bill
                        updated.productName = value
                        updated.markUserEdit(.productName)
                        bill = updated
                    }
                    .accessibilityLabel("商品名")
            }
            .frame(minHeight: 44)

            // 分类
            if bill.type != .transfer && !typeCategories.isEmpty {
                HStack {
                    Text("分类")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("分类", selection: Binding(
                        get: { currentCategoryName },
                        set: {
                            let value = $0.isEmpty ? nil : $0
                            guard bill.category != value else { return }
                            var updated = bill
                            updated.category = value
                            updated.markUserEdit(.category)
                            bill = updated
                        }
                    )) {
                        Text("请选择").tag("")
                        ForEach(typeCategories) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .accessibilityLabel("分类")
                }
                .frame(minHeight: 44)
            }

            if bill.type == .transfer {
                accountRow(
                    title: "转出账户",
                    hint: fromAccountBinding,
                    candidates: sourceCandidates,
                    emptyMessage: sourceEmptyMessage,
                    filterHint: sourceFilterHint
                )
                accountRow(
                    title: "转入账户",
                    hint: destinationAccountBinding,
                    candidates: destinationCandidates,
                    emptyMessage: destinationEmptyMessage,
                    filterHint: destinationFilterHint
                )
            } else {
                accountRow(
                    title: bill.type == .income ? "收款账户" : "付款账户",
                    hint: accountBinding,
                    candidates: accounts,
                    emptyMessage: accounts.isEmpty ? "没有可用账户，请先到资产页添加账户。" : nil,
                    filterHint: nil
                )
            }

            // 时间（精确到分钟）
            HStack {
                Text("时间")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                DatePicker("时间", selection: dateBinding, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .accessibilityLabel("时间")
            }
            .frame(minHeight: 44)

            CaptureEvidenceDisclosure(draft: evidenceDraft)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let amount = bill.amount {
                amountText = abs(amount).formatted(.number.precision(.fractionLength(2)))
            }
            merchantText = bill.merchant ?? ""
            productText = bill.productName ?? ""
        }
    }

    private func accountRow(
        title: String,
        hint: Binding<String?>,
        candidates: [Account],
        emptyMessage: String?,
        filterHint: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if candidates.isEmpty {
                    Text("请选择")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Picker(title, selection: Binding(
                        get: {
                            guard let account = TransferAccountRules.account(
                                matching: hint.wrappedValue,
                                in: accounts
                            ),
                            candidates.contains(where: { $0.id == account.id }) else {
                                return ""
                            }
                            return account.id
                        },
                        set: { hint.wrappedValue = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("请选择").tag("")
                        ForEach(candidates) { account in
                            Text("\(account.name) · \(TransferAccountRules.currencyLabel(account.currency))")
                                .tag(account.id)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel(title)
                }
            }
            .frame(minHeight: 44)

            if let emptyMessage {
                Label(emptyMessage, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let filterHint {
                Text(filterHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static let isoParser = ISO8601DateFormatter()
}

// MARK: - 相机拍照（UIKit 包装）
/// 用系统相机拍一张账单照片，回调 UIImage。
struct CameraPicker: UIViewControllerRepresentable {
    var onPicked: (UIImage?) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let img = info[.originalImage] as? UIImage
            parent.onPicked(img)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}
