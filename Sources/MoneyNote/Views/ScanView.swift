import SwiftUI
import PhotosUI
import UIKit

// MARK: - 截图记账
/// idle 选图 → loading 识别 → confirm 多笔核对入账 / error 重试。
struct ScanView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var pickerItem: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var phase: Phase = .idle
    @State private var bills: [BillInfo] = []
    @State private var receiptUri: String?
    @State private var errorMsg = ""
    @State private var showCamera = false
    @State private var showCameraDenied = false

    enum Phase { case idle, loading, confirm, error }

    var body: some View {
        Form {
            switch phase {
            case .idle:
                Section { idleView }
            case .loading:
                Section { loadingView }
            case .confirm:
                confirmView
            case .error:
                Section { errorView }
            }
        }
        .navigationTitle("截图记账")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if phase == .confirm {
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认记 \(bills.count) 笔") { saveAll() }
                        .fontWeight(.semibold)
                        .disabled(bills.isEmpty)
                        .accessibilityLabel("确认记 \(bills.count) 笔")
                }
            }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await loadAndExtract(item) }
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
    }

    // MARK: - idle
    private var idleView: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "doc.text.viewfinder")
                .font(.system(size: 48))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("拍一张消费截图，帮你记")
                .font(.headline)
            Text("拍照、账单、小票、付款截图都行。AI 识别金额和商户，你核对一下就入账。")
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
                .font(.system(size: 40))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(errorMsg)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("重试") { resetToIdle() }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
                .accessibilityLabel("重试")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.l)
    }

    // MARK: - confirm（多笔可编辑）
    @ViewBuilder private var confirmView: some View {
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
                BillCard(bill: $bills[i], categories: store.categories)
            }
            .onDelete { indexSet in
                bills.remove(atOffsets: indexSet)
            }
        } header: {
            Text("识别完成，请核对")
        } footer: {
            Text("左滑可删除单笔，全部核对无误后点右上角确认。")
        }
    }

    // MARK: - 识别流程
    private func loadAndExtract(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let loaded = UIImage(data: data) else {
            fail("图片读取失败，请重试")
            return
        }
        await runExtract(on: loaded)
    }

    /// 相机拍照后从 UIImage 直接识别
    private func extractFromUIImage(_ uiImage: UIImage) {
        Task { await runExtract(on: uiImage) }
    }

    /// 相册 / 相机共用：识别 → 回填
    private func runExtract(on loaded: UIImage) async {
        image = loaded
        receiptUri = ReceiptStore.save(loaded)
        withAnimation { phase = .loading }
        let start = Date()
        do {
            let extractor = AIExtractor(settings: store.settings.ai, categories: store.categories)
            let result = try await extractor.extract(image: loaded)
            let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
            diagLog("ScanView", "识别完成 用时=\(elapsed)s 笔数=\(result.count) 引擎=\(store.settings.ai.localEngine.rawValue)")
            for (i, b) in result.enumerated() {
                diagLog("ScanView", "#\(i) amount=\(b.amount ?? 0) note=\(b.note ?? "-") cat=\(b.category ?? "-") type=\(b.type.rawValue) time=\(b.time ?? "-") conf=\(b.confidence)")
            }
            guard !result.isEmpty else {
                fail("没识别到账单，换个更清晰的截图试试")
                return
            }
            bills = result
            withAnimation { phase = .confirm }
        } catch {
            let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
            diagLog("ScanView", "识别失败 用时=\(elapsed)s error=\(error.localizedDescription)")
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
        receiptUri = nil
        errorMsg = ""
        withAnimation { phase = .idle }
    }

    // MARK: - 入账
    private func saveAll() {
        guard !bills.isEmpty else { return }
        for bill in bills {
            let tx = bill.toTransaction(
                categories: store.categories,
                accounts: store.accounts,
                bookId: store.currentBookId,
                receiptUri: receiptUri
            )
            store.add(tx)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
    }
}

// MARK: - 单笔账单可编辑卡片
/// 金额 / 商户 / 分类 / 日期均可编辑；通过 @Binding 回写 BillInfo。
struct BillCard: View {
    @Binding var bill: BillInfo
    let categories: [Category]

    @State private var amountText = ""
    @State private var noteText = ""
    @State private var loaded = false

    private var typeCategories: [Category] {
        let target: TxType = bill.type == .income ? .income : (bill.type == .transfer ? .transfer : .expense)
        return categories.filter { $0.type == target }
    }

    private var currentCategoryName: String {
        if let hint = bill.category, typeCategories.contains(where: { $0.name == hint }) {
            return hint
        }
        return typeCategories.first?.name ?? ""
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: { Self.isoParser.date(from: bill.time ?? "") ?? Date() },
            set: { bill.time = Self.isoParser.string(from: $0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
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
                        let cleaned = v.replacingOccurrences(of: ",", with: "")
                        if let d = Double(cleaned) {
                            bill.amount = (bill.type == .income ? 1 : -1) * d
                        }
                    }
                    .accessibilityLabel("金额")
            }
            .frame(minHeight: 44)

            // 商户
            HStack {
                Text("商户")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("商户/备注", text: $noteText)
                    .multilineTextAlignment(.trailing)
                    .onChange(of: noteText) { _, v in
                        bill.note = v.isEmpty ? nil : v
                    }
                    .accessibilityLabel("商户")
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
                        set: { bill.category = $0 }
                    )) {
                        ForEach(typeCategories) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .accessibilityLabel("分类")
                }
                .frame(minHeight: 44)
            }

            // 日期
            HStack {
                Text("日期")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                DatePicker("日期", selection: dateBinding, displayedComponents: .date)
                    .labelsHidden()
                    .accessibilityLabel("日期")
            }
            .frame(minHeight: 44)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let amount = bill.amount {
                amountText = String(format: "%.2f", abs(amount))
            }
            noteText = bill.note ?? ""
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
