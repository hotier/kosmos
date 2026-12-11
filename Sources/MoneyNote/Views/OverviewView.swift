import SwiftUI
import Charts

// MARK: - 数据速览（小组件看板）
/// 桌面小组件的 App 内等价预览：今日收支、本月概览、近 7 天支出、账户速览。
struct OverviewView: View {
    @Environment(Store.self) private var store

    private var month: String { store.currentMonth() }
    private var monthSummary: (income: Int, expense: Int) { store.summary(month: month) }
    private var todaySummary: (income: Int, expense: Int) { store.todaySummary() }
    private var last7: [(day: String, expense: Int)] { store.last7DaysExpense() }

    var body: some View {
        List {
            todaySection
            sevenDaySection
            monthSection
            accountsSection
        }
        .navigationTitle("数据速览")
        .navigationBarTitleDisplayMode(.large)
    }

    // MARK: 今日
    private var todaySection: some View {
        Section {
            HStack(spacing: 12) {
                summaryTile(title: "今日支出", cents: todaySummary.expense, color: Theme.expense)
                summaryTile(title: "今日收入", cents: todaySummary.income, color: Theme.income)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    // MARK: 近 7 天柱状
    private var sevenDaySection: some View {
        Section("近 7 天支出") {
            Chart(last7, id: \.day) { item in
                BarMark(
                    x: .value("日", shortDay(item.day)),
                    y: .value("支出", Double(item.expense) / 100)
                )
                .foregroundStyle(Theme.accent.gradient)
                .cornerRadius(4)
            }
            .frame(height: 140)
            .chartYAxis {
                AxisMarks(position: .leading)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: 本月
    private var monthSection: some View {
        Section("本月概览") {
            HStack {
                Label("结余", systemImage: "equal.circle")
                Spacer()
                Text("¥\(Money.grouped(monthSummary.income - monthSummary.expense))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack {
                Label("总支出", systemImage: "arrow.up.right")
                Spacer()
                Text("¥\(Money.grouped(monthSummary.expense))")
                    .monospacedDigit()
                    .foregroundStyle(Theme.expense)
            }
            HStack {
                Label("总收入", systemImage: "arrow.down.left")
                Spacer()
                Text("¥\(Money.grouped(monthSummary.income))")
                    .monospacedDigit()
                    .foregroundStyle(Theme.income)
            }
        }
    }

    // MARK: 账户速览
    private var accountsSection: some View {
        Section("账户余额") {
            ForEach(store.accounts) { account in
                HStack {
                    Image(systemName: account.icon)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 24)
                    Text(account.name)
                    Spacer()
                    Text("¥\(Money.grouped(store.accountBalance(account.id)))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Label("净资产", systemImage: "chart.bar.fill")
                    .fontWeight(.semibold)
                Spacer()
                Text("¥\(Money.grouped(store.netWorth))")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
        }
    }

    private func summaryTile(title: String, cents: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("¥\(Money.grouped(cents))")
                .font(.title3.weight(.bold))
                .foregroundStyle(color)
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func shortDay(_ day: String) -> String {
        // "yyyy-MM-dd" -> "d日"
        let parts = day.split(separator: "-")
        guard parts.count == 3, let d = Int(parts[2]) else { return day }
        return "\(d)"
    }
}
