import SwiftUI
import AppIntents

// MARK: - 自动记账
/// 说明快捷指令用法 + 关键词自动分类规则 + 站内"一句话记账"演示。
struct AutoRecordView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var quickNote = ""
    @State private var quickAmount = ""
    @State private var quickType: TxType = .expense
    @State private var lastAdded: String?

    private var canQuickAdd: Bool {
        (Double(quickAmount.replacingOccurrences(of: ",", with: "")) ?? 0) > 0
    }

    /// 关键词规则展示用（与 Store.autoCategoryId 的逻辑一致）。
    private let ruleSamples: [(String, String)] = [
        ("午饭 / 美团 / 奶茶", "餐饮"),
        ("滴滴 / 地铁 / 加油", "交通"),
        ("淘宝 / 超市 / 买", "购物"),
        ("电影 / 游戏 / 旅游", "娱乐"),
        ("药 / 医院 / 体检", "医疗"),
        ("房租 / 水费 / 电费", "居住"),
        ("工资 / 薪", "工资"),
    ]

    var body: some View {
        List {
            quickAddSection
            shortcutSection
            rulesSection
        }
        .navigationTitle("自动记账")
        .navigationBarTitleDisplayMode(.large)
    }

    // MARK: 站内一句话记账
    private var quickAddSection: some View {
        Section {
            Picker("类型", selection: $quickType) {
                Text("支出").tag(TxType.expense)
                Text("收入").tag(TxType.income)
            }
            .pickerStyle(.segmented)

            TextField("备注，如：午饭 美团", text: $quickNote)
                .textInputAutocapitalization(.never)

            HStack {
                Text("¥")
                    .foregroundStyle(Theme.accent)
                TextField("金额（元）", text: $quickAmount)
                    .keyboardType(.decimalPad)
            }

            Button {
                quickAdd()
            } label: {
                Label("记一笔（自动归类）", systemImage: "bolt.fill")
            }
            .disabled(!canQuickAdd)

            if let lastAdded {
                Label(lastAdded, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.income)
            }
        } header: {
            Text("一句话记账")
        } footer: {
            Text("输入备注和金额，系统按关键词自动归类并记账。")
        }
    }

    // MARK: 快捷指令入口
    private var shortcutSection: some View {
        Section {
            if #available(iOS 16.0, *) {
                ShortcutsLink()
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("对 Siri 说", systemImage: "mic.fill")
                    .font(.subheadline.weight(.semibold))
                Text("「用 MoneyNote 记一笔」")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("也可在「快捷指令」App 中添加到桌面或自动化，实现真正的自动记账（如收到支付短信后触发、每天定时提醒记账）。")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
        } header: {
            Text("快捷指令 / Siri")
        }
    }

    // MARK: 关键词规则
    private var rulesSection: some View {
        Section {
            ForEach(ruleSamples, id: \.0) { sample in
                HStack {
                    Text(sample.0)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(sample.1)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.accent)
                }
            }
        } header: {
            Text("自动分类关键词")
        } footer: {
            Text("备注命中左列关键词时，自动归入右列分类；未命中归入「其他」。")
        }
    }

    // MARK: - 逻辑
    private func quickAdd() {
        let cleaned = quickAmount.replacingOccurrences(of: ",", with: "")
        let yuan = Double(cleaned) ?? 0
        let cents = Int((yuan * 100).rounded())
        guard cents > 0 else { return }
        let tx = store.quickAdd(note: quickNote, amountCents: cents, type: quickType)
        let categoryName = store.category(tx.categoryId)?.name ?? "未分类"
        lastAdded = "已记：\(quickNote.isEmpty ? "无备注" : quickNote) ¥\(Money.display(cents)) · \(categoryName)"
        quickNote = ""
        quickAmount = ""
    }
}
