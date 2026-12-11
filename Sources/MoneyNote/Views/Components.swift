import SwiftUI

// MARK: - 共享 UI 组件（各页面复用）

/// 交易行：分类图标 + 名称/备注/账户 + 金额。
struct TransactionRow: View {
    let tx: Transaction
    let category: Category?
    let account: Account?
    let toAccount: Account?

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

            Text("\(tx.signPrefix)¥\(Money.display(tx.amountCents))")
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
            if let note = tx.note, !note.isEmpty {
                Text(note)
            }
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
        let notePart = (tx.note?.isEmpty == false) ? "，\(tx.note!)" : ""
        return "\(categoryName)\(notePart)，\(tx.type.displayName) \(Money.display(tx.amountCents)) 元"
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

/// 空状态占位。
struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .accessibilityElement(children: .contain)
    }
}
