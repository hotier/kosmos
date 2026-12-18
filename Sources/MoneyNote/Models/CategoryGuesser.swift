import Foundation

// MARK: - 关键词 → 分类名 规则（共享一份，避免 RuleNLEngine / Store 各处重复写）
/// 只做「文本里出现关键词 → 返回分类名字（如 "餐饮"）」，调用方再按自己的 category 池匹配 id。
enum CategoryGuesser {
    /// 关键词表（并集了原 RuleNLEngine.guessCategory / guessCategoryForScreenshot / Store.autoCategoryId）
    static let rules: [(keys: [String], name: String)] = [
        (["早饭", "午饭", "晚饭", "餐", "吃", "饭", "外卖", "咖啡", "奶茶", "饮料", "火锅", "米线", "砂锅", "炸鸡", "饮品", "食品", "美团", "饿了么"], "餐饮"),
        (["打车", "地铁", "公交", "加油", "停车", "高铁", "机票", "车费", "网约车", "滴滴"], "交通"),
        (["超市", "商场", "网购", "衣服", "鞋", "淘宝", "京东", "拼多多", "购物", "旗舰店", "买"], "购物"),
        (["房租", "水电", "物业", "电费", "水费", "燃气"], "居住"),
        (["电影", "游戏", "演出", "娱乐", "唱歌", "KTV", "旅游"], "娱乐"),
        (["医院", "药", "看病", "体检", "挂号"], "医疗"),
        (["书", "学费", "培训", "课程", "教育"], "教育"),
        (["工资", "薪"], "工资"),
        (["奖金", "红包"], "奖金"),
        (["理财", "利息", "分红", "基金"], "理财"),
    ]

    /// 文本命中关键词 → 返回分类名；未命中返回 nil
    static func guessName(_ text: String) -> String? {
        for r in rules where r.keys.contains(where: { text.contains($0) }) { return r.name }
        return nil
    }
}
