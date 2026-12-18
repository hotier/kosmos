import Foundation

/// 把会进入本地模型 Prompt 的不可信文本限制在纯数据范围内。
/// 除了处理角色标签，还要打断 llama.cpp 在 `parse_special=true` 下识别的控制 token。
enum AssistantPromptSanitizer {
    private static let replacements: [(String, String)] = [
        ("<</SYS>>", "‹‹/SYS››"),
        ("<<SYS>>", "‹‹SYS››"),
        ("[/INST]", "[‹/INST›]"),
        ("[INST]", "[‹INST›]"),
        ("<|", "‹|"),
        ("|>", "|›"),
        ("<think>", "‹think›"),
        ("</think>", "‹/think›"),
        ("<end_of_utterance>", "‹end_of_utterance›"),
        ("<start_of_turn>", "‹start_of_turn›"),
        ("<end_of_turn>", "‹end_of_turn›"),
        ("<start_of_image>", "‹start_of_image›"),
        ("<end_of_image>", "‹end_of_image›"),
        ("<image>", "‹image›"),
        ("</image>", "‹/image›"),
        ("<tool_call>", "‹tool_call›"),
        ("</tool_call>", "‹/tool_call›"),
        ("<start_of_text>", "‹start_of_text›"),
        ("<end_of_text>", "‹end_of_text›"),
        ("</s>", "‹/s›"),
        ("<s>", "‹s›"),
        ("<unk>", "‹unk›"),
        ("<pad>", "‹pad›"),
        ("<bos>", "‹bos›"),
        ("<eos>", "‹eos›"),
    ]

    static func untrusted(_ raw: String) -> String {
        var result = raw
        for (token, replacement) in replacements {
            result = result.replacingOccurrences(
                of: token,
                with: replacement,
                options: .caseInsensitive
            )
        }
        return result
    }
}
