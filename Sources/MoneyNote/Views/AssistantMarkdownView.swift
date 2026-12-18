import SwiftUI

/// 助手回答的原生 Markdown 展示。
///
/// 块级结构由轻量解析器拆分，行内样式交给系统的 AttributedString Markdown 解析，
/// 不依赖第三方库；流式输出中的未闭合语法会安全回退为可读文本。
struct AssistantMarkdownView: View {
    let text: String

    private var blocks: [AssistantMarkdownBlock] {
        AssistantMarkdownParser.parse(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: AssistantMarkdownBlock) -> some View {
        switch block {
        case .paragraph(let source):
            inlineText(source)
                .font(.body)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case .heading(let level, let source):
            inlineText(source)
                .font(headingFont(level))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, level <= 2 ? 2 : 0)

        case .unorderedList(let items):
            listView(items: items, orderedStart: nil)

        case .orderedList(let start, let items):
            listView(items: items, orderedStart: start)

        case .blockquote(let source):
            inlineText(source)
                .font(.body)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.leading, 14)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.accentColor.opacity(0.55))
                        .frame(width: 3)
                }

        case .divider:
            Divider()
                .accessibilityHidden(true)

        case .codeBlock(let code):
            Text(code)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.primary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    Color(.secondarySystemFill),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                }
        }
    }

    private func inlineText(_ source: String) -> Text {
        Text(AssistantMarkdownInlineParser.attributed(source))
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title2.weight(.bold)
        case 2: return .title3.weight(.bold)
        case 3: return .headline
        default: return .subheadline.weight(.semibold)
        }
    }

    private func listView(
        items: [AssistantMarkdownListItem],
        orderedStart: Int?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(marker(for: item, index: index, orderedStart: orderedStart))
                        .font(orderedStart == nil ? .body : .body.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 22, alignment: .trailing)
                    inlineText(item.source)
                        .font(.body)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.leading, CGFloat(item.indentLevel) * 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func marker(
        for item: AssistantMarkdownListItem,
        index: Int,
        orderedStart: Int?
    ) -> String {
        if let orderedStart {
            return "\(orderedStart + index)."
        }
        switch item.indentLevel % 3 {
        case 0: return "•"
        case 1: return "◦"
        default: return "▪"
        }
    }
}

// MARK: - 行内解析

private enum AssistantMarkdownInlineParser {
    static func attributed(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: source, options: options))
            ?? AttributedString(source)
    }
}

// MARK: - 块级解析

private struct AssistantMarkdownListItem {
    let indentLevel: Int
    let source: String
}

private enum AssistantMarkdownBlock {
    case paragraph(String)
    case heading(level: Int, source: String)
    case unorderedList([AssistantMarkdownListItem])
    case orderedList(start: Int, items: [AssistantMarkdownListItem])
    case blockquote(String)
    case divider
    case codeBlock(String)
}

private enum AssistantMarkdownParser {
    private enum ListMarker {
        case unordered(indent: Int, source: String)
        case ordered(indent: Int, number: Int, source: String)
    }

    static func parse(_ source: String) -> [AssistantMarkdownBlock] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [AssistantMarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            if let fence = fenceStart(in: trimmed) {
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    if isFenceClose(lines[index], marker: fence.marker, minimumLength: fence.length) {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.codeBlock(codeLines.joined(separator: "\n")))
                continue
            }

            if isHorizontalRule(trimmed) {
                blocks.append(.divider)
                index += 1
                continue
            }

            if let heading = heading(in: line) {
                blocks.append(.heading(level: heading.level, source: heading.source))
                index += 1
                continue
            }

            if isBlockquoteLine(line) {
                var quoteLines: [String] = []
                while index < lines.count, isBlockquoteLine(lines[index]) {
                    quoteLines.append(stripBlockquotePrefix(lines[index]))
                    index += 1
                }
                blocks.append(.blockquote(quoteLines.joined(separator: "\n")))
                continue
            }

            if let marker = listMarker(in: line) {
                switch marker {
                case .unordered:
                    var items: [AssistantMarkdownListItem] = []
                    while index < lines.count,
                          case .unordered(let indent, let itemSource) = listMarker(in: lines[index]) {
                        items.append(AssistantMarkdownListItem(
                            indentLevel: indent,
                            source: itemSource
                        ))
                        index += 1
                    }
                    blocks.append(.unorderedList(items))

                case .ordered(_, let start, _):
                    var items: [AssistantMarkdownListItem] = []
                    while index < lines.count,
                          case .ordered(let indent, _, let itemSource) = listMarker(in: lines[index]) {
                        items.append(AssistantMarkdownListItem(
                            indentLevel: indent,
                            source: itemSource
                        ))
                        index += 1
                    }
                    blocks.append(.orderedList(start: start, items: items))
                }
                continue
            }

            var paragraphLines: [String] = [trimmingLeadingIndent(line)]
            index += 1
            while index < lines.count {
                let candidate = lines[index]
                let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                if candidateTrimmed.isEmpty
                    || fenceStart(in: candidateTrimmed) != nil
                    || isHorizontalRule(candidateTrimmed)
                    || heading(in: candidate) != nil
                    || isBlockquoteLine(candidate)
                    || listMarker(in: candidate) != nil {
                    break
                }
                paragraphLines.append(trimmingLeadingIndent(candidate))
                index += 1
            }
            blocks.append(.paragraph(paragraphLines.joined(separator: "\n")))
        }
        return blocks
    }

    private static func fenceStart(in trimmed: String) -> (marker: Character, length: Int)? {
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let length = trimmed.prefix { $0 == marker }.count
        guard length >= 3 else { return nil }
        return (marker, length)
    }

    private static func isFenceClose(
        _ line: String,
        marker: Character,
        minimumLength: Int
    ) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let length = trimmed.prefix { $0 == marker }.count
        guard length >= minimumLength else { return false }
        return trimmed.dropFirst(length).allSatisfy(\.isWhitespace)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { !$0.isWhitespace }
        guard compact.count >= 3, let first = compact.first,
              first == "-" || first == "*" || first == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func heading(in line: String) -> (level: Int, source: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let level = trimmed.prefix { $0 == "#" }.count
        guard level > 0, level <= 6 else { return nil }
        let remainder = String(trimmed.dropFirst(level))
        guard let first = remainder.first, first.isWhitespace else { return nil }
        var source = remainder.trimmingCharacters(in: .whitespaces)
        let trailingHashes = source.reversed().prefix { $0 == "#" }.count
        if trailingHashes > 0, trailingHashes < source.count {
            let boundary = source.index(
                source.endIndex,
                offsetBy: -(trailingHashes + 1)
            )
            if source[boundary].isWhitespace {
                source.removeLast(trailingHashes)
            }
        }
        source = source.trimmingCharacters(in: .whitespaces)
        guard !source.isEmpty else { return nil }
        return (level, source)
    }

    private static func isBlockquoteLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
    }

    private static func stripBlockquotePrefix(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.first == ">" else { return trimmed }
        let remainder = trimmed.dropFirst()
        if remainder.first == " " {
            return String(remainder.dropFirst())
        }
        return String(remainder)
    }

    private static func listMarker(in line: String) -> ListMarker? {
        let leadingSpaces = line.prefix { $0 == " " || $0 == "\t" }
        let indentLevel = leadingSpaces.reduce(0) { partial, character in
            partial + (character == "\t" ? 2 : 1)
        } / 2
        let trimmed = String(line.dropFirst(leadingSpaces.count))
        guard !trimmed.isEmpty else { return nil }

        if let marker = trimmed.first, marker == "-" || marker == "*" || marker == "+" {
            let remainder = String(trimmed.dropFirst())
            guard remainder.first == " " || remainder.first == "\t" else { return nil }
            return .unordered(
                indent: indentLevel,
                source: remainder.trimmingCharacters(in: .whitespaces)
            )
        }

        let digits = trimmed.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let remainder = trimmed.dropFirst(digits.count)
        guard let punctuation = remainder.first, punctuation == "." || punctuation == ")",
              let number = Int(digits) else {
            return nil
        }
        let content = String(remainder.dropFirst())
        guard content.first == " " || content.first == "\t" else { return nil }
        return .ordered(
            indent: indentLevel,
            number: number,
            source: content.trimmingCharacters(in: .whitespaces)
        )
    }

    private static func trimmingLeadingIndent(_ line: String) -> String {
        String(line.drop { $0 == " " || $0 == "\t" })
    }
}
