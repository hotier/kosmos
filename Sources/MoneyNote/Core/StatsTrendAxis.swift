import Foundation

enum StatsTrendAxis {
    static func tickIndices(count: Int, maximum: Int) -> [Int] {
        guard count > 0, maximum > 0 else { return [] }
        guard count > maximum else { return Array(0..<count) }
        guard maximum > 1 else { return [0] }

        let divisor = maximum - 1
        // 首尾刻度贴着绘图区边缘时，Swift Charts 会裁掉靠右的文字。
        // 长区间预留 10% 的尾部空间，确保最后一个日期标签完整显示。
        let fullSpan = count - 1
        let trailingInset = max(1, Int((Double(fullSpan) * 0.10).rounded(.up)))
        let span = max(fullSpan - trailingInset, 0)
        return (0..<maximum).map { slot in
            (slot * span + divisor / 2) / divisor
        }
    }
}
