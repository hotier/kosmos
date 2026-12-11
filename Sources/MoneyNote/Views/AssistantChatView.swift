import SwiftUI
import Foundation

// MARK: - AI 助手「文字记账」聊天页
/// 用户输入自然语言（如“午饭25”），云端 LLM 解析为账单，
/// 助手气泡展示识别结果 + 「确认记账」按钮，点击写入当前账本。
struct AssistantChatView: View {
    @Environment(Store.self) private var store

    // 消息模型
    struct ChatMessage: Identifiable {
        enum Role { case user, assistant }
        let id = UUID()
        let role: Role
        var text: String
        /// 助手解析出的待确认账单（可空）
        var bill: BillInfo? = nil
        /// 该条已确认入账
        var confirmed: Bool = false
    }

    @State private var messages: [ChatMessage] = [
        ChatMessage(role: .assistant,
                    text: "你好，我是 AI 助手。直接告诉我这一笔，比如「午饭 25」「打车 30 元」。")
    ]
    @State private var input: String = ""
    @State private var isSending = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        Group {
            VStack(spacing: 0) {
                messageList
                inputBar
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("AI助手")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - 消息列表
    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(messages) { message in
                        bubble(for: message)
                            .id(message.id)
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.m)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _, _ in
                if let last = messages.last {
                    withAnimation(.snappy) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    // MARK: - 单条气泡
    @ViewBuilder
    private func bubble(for message: ChatMessage) -> some View {
        let isUser = message.role == .user
        HStack(alignment: .bottom, spacing: Theme.Spacing.s) {
            if isUser { Spacer(minLength: 48) }

            VStack(alignment: isUser ? .trailing : .leading, spacing: Theme.Spacing.s) {
                if let bill = message.bill {
                    billCard(bill, confirmed: message.confirmed)
                } else if !message.text.isEmpty {
                    Text(message.text)
                        .font(.body)
                        .foregroundStyle(isUser ? .white : .primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(isUser ? Theme.accent : Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)

            if !isUser { Spacer(minLength: 48) }
        }
    }

    // MARK: - 账单确认卡片
    private func billCard(_ bill: BillInfo, confirmed: Bool) -> some View {
        let cents = bill.amount.map { Int((abs($0) * 100).rounded()) } ?? 0
        let categoryName = store.category(
            BillInfo.mapCategory(bill.category, categories: store.categories, type: bill.type)
        )?.name ?? (bill.category ?? "未分类")

        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Theme.accent)
                Text("识别到")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "¥\(Money.display(cents))")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.amountColor(for: bill.type))
                Text(categoryName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let note = bill.note, !note.isEmpty {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if confirmed {
                Label("已记账", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.income)
            } else {
                Button {
                    confirmBill(bill, messageID: messages.last(where: { $0.bill == bill })?.id)
                } label: {
                    Text("确认记账")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.accent)
                        .clipShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("确认记账")
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: 300, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    // MARK: - 输入栏（液态玻璃）
    private var inputBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            TextField("例如：午饭 25", text: $input, axis: .vertical)
                .lineLimit(1...4)
                .focused($inputFocused)
                .font(.body)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .submitLabel(.send)
                .onSubmit { send() }

            Button {
                send()
            } label: {
                Image(systemName: isSending ? "hourglass" : "arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Theme.accent)
                    .clipShape(Circle())
                    .opacity(canSend ? 1 : 0.4)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(inputBarBackground)
    }

    private var canSend: Bool {
        !isSending && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder private var inputBarBackground: some View {
        let shape = Rectangle()
        if #available(iOS 26.0, *) {
            shape.fill(.clear)
                .glassEffect(.regular, in: shape)
                .ignoresSafeArea(edges: .bottom)
        } else {
            shape.fill(.ultraThinMaterial)
                .overlay(alignment: .top) {
                    Divider()
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: - 动作
    private func confirmBill(_ bill: BillInfo, messageID: UUID?) {
        let tx = bill.toTransaction(
            categories: store.categories,
            accounts: store.accounts,
            bookId: store.currentBookId,
            receiptUri: nil
        )
        store.add(tx)
        inputFocused = false
        if let messageID, let index = messages.firstIndex(where: { $0.id == messageID }) {
            messages[index].confirmed = true
        }
        messages.append(ChatMessage(role: .assistant, text: "已记账 ✓"))
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        input = ""
        messages.append(ChatMessage(role: .user, text: text))

        let ai = store.settings.ai
        isSending = true
        Task {
            // 有云端 Key 时走云端；否则（或无网）走本地引擎链（MiniCPM-V → 系统模型 → 规则）。
            var bills: [BillInfo] = []
            var usedText = ""
            if !ai.cloudAPIKey.isEmpty {
                if let cloudBills = try? await requestBills(text: text, ai: ai), !cloudBills.isEmpty {
                    bills = cloudBills
                    usedText = LocalEngineUsed.cloud.rawValue
                }
            }
            if bills.isEmpty {
                let ctx = LocalAIContext(categories: store.categories)
                let local = await LocalAIRouter.parseText(text, settings: ai, context: ctx)
                bills = local.bills
                if !local.bills.isEmpty { usedText = local.used.rawValue }
            }

            await MainActor.run {
                isSending = false
                if bills.isEmpty {
                    messages.append(ChatMessage(role: .assistant, text: "没能识别出金额，再说清楚一点，比如「午饭 25」。"))
                } else {
                    for (i, bill) in bills.enumerated() {
                        var text = ""
                        if i == 0 { text = "（\(usedText)）" }
                        messages.append(ChatMessage(role: .assistant, text: text, bill: bill))
                    }
                }
            }
        }
    }

    // MARK: - 云端请求（OpenAI 兼容）
    private func requestBills(text: String, ai: AISettings) async throws -> [BillInfo] {
        let base = ai.cloudBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/chat/completions") else {
            throw AIError.httpError(-1)
        }

        let categoryNames = store.categories.map { $0.name }
        let prompt = Self.buildInstruction(text: text, categories: categoryNames)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(ai.cloudAPIKey)", forHTTPHeaderField: "Authorization")

        let body: [String: Any] = [
            "model": ai.cloudModel,
            "temperature": 0.1,
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw AIError.httpError((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw AIError.parseError
        }
        return AIExtractor.parseBills(content)
    }

    // MARK: - 记账指令 Prompt
    private static func buildInstruction(text: String, categories: [String]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let now = formatter.string(from: Date())
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"

        return """
        你是记账助手。把用户这句自然语言转换成一条记账 JSON 数组，只返回 JSON，不要解释。

        当前时间：\(now)
        \(catLine)

        用户的话：\(text)

        输出格式（始终返回 JSON 数组，即使只有一笔）：
        [{"amount": 金额数字(支出为负、收入为正), "note": "备注≤15字", "category": "从可选分类中选", "type": "expense|income|transfer", "date": "yyyy-MM-dd"}]

        只返回 JSON 数组，不要任何多余文字。
        """
    }

    // MARK: - 复用 BillInfo 容错解析（借 AIExtractor 静态解析逻辑）
}
