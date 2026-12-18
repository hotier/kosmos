import SwiftUI

// MARK: - 共享 UI 组件（各页面复用）

/// 交易行：分类图标 + 名称/备注/账户 + 金额。
struct TransactionRow: View {
    let tx: Transaction
    let category: Category?
    let account: Account?
    let toAccount: Account?
    var hideAmount: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: category?.icon ?? "ellipsis.circle.fill")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.categoryColor(category?.id ?? "other"))
                .frame(width: 40, height: 40)
                .background(Theme.categoryColor(category?.id ?? "other").opacity(0.15))
                .clipShape(Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(category?.name ?? "未分类")
                    .font(.body)
                    .foregroundStyle(.primary)
                subtitle
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text(hideAmount ? "••••" : "\(tx.signPrefix)¥\(Money.display(tx.amountCents))")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.amountColor(for: tx.type))
                .monospacedDigit()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
    }

    @ViewBuilder private var subtitle: some View {
        HStack(spacing: 6) {
            let t = AppDate.timePart(tx.date)
            if !t.isEmpty { Text(t).monospacedDigit() }
            let m = tx.merchantOrNote
            if !m.isEmpty { Text(m) }
            if let p = tx.productName, !p.isEmpty { Text("· \(p)") }
            switch tx.type {
            case .transfer:
                if let a = account?.name, let b = toAccount?.name {
                    Text("\(a) → \(b)")
                }
            default:
                if let account { Text("· \(account.name)") }
            }
        }
    }

    private var accessibilityDescription: String {
        let categoryName = category?.name ?? "未分类"
        let m = tx.merchantOrNote
        let notePart = m.isEmpty ? "" : "，\(m)"
        let amountPart = hideAmount
            ? "金额已隐藏"
            : "\(tx.type.displayName) \(Money.display(tx.amountCents)) 元"
        return "\(categoryName)\(notePart)，\(amountPart)"
    }
}

/// 分类选择胶囊（AddView / ScanView 复用）。
struct CategoryChip: View {
    let category: Category
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: category.icon)
                    .font(.system(size: 20))
                    .foregroundStyle(selected ? .white : Theme.categoryColor(category.id))
                    .frame(width: 44, height: 44)
                    .background(selected ? Theme.categoryColor(category.id) : Theme.categoryColor(category.id).opacity(0.15))
                    .clipShape(Circle())
                Text(category.name)
                    .font(.caption2)
                    .foregroundStyle(selected ? Theme.categoryColor(category.id) : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// 顶部月度切换菜单（HomeView / StatsView / BudgetView 复用）。
struct MonthPickerMenu: View {
    let months: [String]
    @Binding var selected: String
    var trailingIcon: String = "chevron.down"

    var body: some View {
        Menu {
            ForEach(months, id: \.self) { month in
                Button {
                    selected = month
                } label: {
                    if month == selected {
                        Label(MonthFormatter.display(month), systemImage: "checkmark")
                    } else {
                        Text(MonthFormatter.display(month))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(MonthFormatter.display(selected))
                    .font(.subheadline.weight(.medium))
                Image(systemName: trailingIcon)
                    .font(.caption2)
            }
        }
        .accessibilityLabel("切换月份，当前 \(MonthFormatter.display(selected))")
    }
}

/// 账本切换按钮与紧凑选择弹层（HomeView / StatsView 复用）。
struct BookSwitcherButton: View {
    @Environment(Store.self) private var store
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: store.currentBook.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Text(store.currentBook.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 120, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(GlassCapsuleShape(interactive: true))
            .clipShape(Capsule(style: .continuous))
            .contentShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换账本，当前 \(store.currentBook.name)")
        .accessibilityValue(isPresented ? "已展开" : "已收起")
        .accessibilityHint(isPresented ? "收起账本列表" : "展开账本列表")
        .popover(
            isPresented: $isPresented,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            bookPicker
                .presentationCompactAdaptation(.popover)
        }
    }

    private var bookPicker: some View {
        VStack(spacing: 2) {
            ForEach(store.books) { book in
                let selected = book.id == store.currentBookId
                Button {
                    store.switchBook(book.id)
                    isPresented = false
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: book.icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? Theme.accent : .secondary)
                            .frame(width: 20)
                            .accessibilityHidden(true)
                        Text(book.name)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 180, alignment: .leading)
                        Spacer(minLength: 12)
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 18)
                            .opacity(selected ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(selected ? Theme.accent.opacity(0.12) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(book.name)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(6)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 系统分隔线：与原生 List / Form 保持同一套颜色和深浅语义。
struct SubtleDivider: View {
    var leadingInset: CGFloat = 0

    var body: some View {
        Divider()
            .padding(.leading, leadingInset)
            .accessibilityHidden(true)
    }
}
