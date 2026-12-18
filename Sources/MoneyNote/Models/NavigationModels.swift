import Foundation

// MARK: - 侧边栏导航目的地
/// 侧边栏与首页入口点击后的目标页面。
enum SidebarDestination: String, Identifiable, Hashable, CaseIterable {
    case stats = "统计"
    case assets = "资产管理"
    case books = "账本"
    case budget = "预算管理"
    case savings = "攒钱计划"
    case widget = "数据速览"
    case categories = "分类管理"
    case scan = "截图记账"
    case importExport = "导入导出"
    case autoRecord = "自动记账"
    case scheduled = "周期记账"
    case settings = "设置"

    var id: String { rawValue }

    /// 对应 SF Symbol
    var symbolName: String {
        switch self {
        case .stats: return "chart.pie"
        case .assets: return "creditcard"
        case .books: return "book.closed"
        case .budget: return "target"
        case .savings: return "banknote"
        case .widget: return "chart.xyaxis.line"
        case .categories: return "tag"
        case .scan: return "doc.viewfinder"
        case .importExport: return "square.and.arrow.up.on.square"
        case .autoRecord: return "wand.and.stars"
        case .scheduled: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}
