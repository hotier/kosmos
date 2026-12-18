#if DEBUG
import SwiftUI
import UIKit

struct DebugBridgeSettingsSection: View {
    @State private var bridge = DebugBridgeRuntime.shared
    @State private var copiedValue: String?

    var body: some View {
        Section {
            Toggle("启用只读调试桥", isOn: enabledBinding)
                .tint(Theme.accent)

            if bridge.isEnabled {
                if bridge.isListening, let port = bridge.endpoint?.port {
                    HStack(spacing: 12) {
                        Text("状态")
                        Spacer(minLength: 12)
                        Label {
                            Text(verbatim: "正在监听 \(String(port))")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        .foregroundStyle(Theme.income)
                    }
                } else {
                    HStack(spacing: 12) {
                        Text("状态")
                        Spacer(minLength: 12)
                        Label("等待 App 进入前台", systemImage: "clock")
                            .foregroundStyle(.secondary)
                    }
                }

                if bridge.isListening, let endpoint = bridge.endpoint {
                    LabeledContent("面板地址") {
                        Text(verbatim: endpoint.origin)
                            .font(.system(.footnote, design: .monospaced))
                            .multilineTextAlignment(.trailing)
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("本次会话令牌")
                            Spacer()
                            Button(copiedValue == endpoint.token ? "已复制" : "复制") {
                                copy(endpoint.token, label: endpoint.token)
                            }
                            .font(.footnote)
                        }
                        Text(verbatim: endpoint.token)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Windows 转发命令")
                            Spacer()
                            Button(copiedValue == endpoint.iproxyCommand() ? "已复制" : "复制") {
                                copy(endpoint.iproxyCommand(), label: endpoint.iproxyCommand())
                            }
                            .font(.footnote)
                        }
                        Text(verbatim: endpoint.iproxyCommand())
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text("在已识别 iPhone 且安装 iproxy 的 Windows/WSL 终端运行命令，再打开上面的面板地址并输入本次令牌。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Label(
                        "截图、日志、OCR 与账本摘要可能包含真实消费信息，请仅在本人电脑上使用。",
                        systemImage: "lock.shield"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } else if let error = bridge.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                }
            }
        } header: {
            Text("调试桥")
        } footer: {
            Text(
                "仅 Debug 构建提供，正式包会编译剔除。调试桥只监听设备 127.0.0.1，页面和接口均为只读；"
                    + "令牌仅保留在本次进程内存中。进入后台会停止监听，回到前台恢复使用同一令牌；"
                    + "关闭后重新启用或重启 App 才会轮换令牌。"
            )
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { bridge.isEnabled },
            set: { bridge.setEnabled($0) }
        )
    }

    private func copy(_ value: String, label: String) {
        UIPasteboard.general.string = value
        copiedValue = label
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard copiedValue == label else { return }
            copiedValue = nil
        }
    }
}
#endif
