import Foundation

/// 意图 JSON 的 GBNF 语法（llama.cpp `llama_sampler_init_grammar(root: "root")`）。
///
/// 目标：把“必须输出合法 JSON、必须是 `{"operations":[...]}`、type 必须是已知操作”
/// 从提示词要求变成解码约束。语法保持宽松的字段集（任意额外字段），
/// 语义正确性仍由 `AssistantIntentValidator` 与执行器强校验。
enum AssistantIntentGrammar {
    static let envelope: String = #"""
    root ::= ws "{" ws "\"operations\"" ws ":" ws operations ws "}" ws
    operations ::= "[" ws (operation (ws "," ws operation)*)? ws "]"
    operation ::= "{" ws "\"type\"" ws ":" ws operationType (ws "," ws member)* ws "}"
    operationType ::= "\"query_summary\"" | "\"query_categories\"" | "\"query_top\"" | "\"query_transactions\"" | "\"query_monthly_trend\"" | "\"search_transactions\"" | "\"list_recent\"" | "\"list_categories\"" | "\"list_accounts\"" | "\"query_budget\"" | "\"add_transaction\"" | "\"update_transaction\"" | "\"delete_transaction\"" | "\"set_budget\"" | "\"reply\""
    member ::= kindMember | sortMember | inheritMember | string ws ":" ws value
    kindMember ::= "\"kind\"" ws ":" ws kindValue
    kindValue ::= "\"expense\"" | "\"income\"" | "\"transfer\"" | "\"balance\"" | "\"all\"" | "\"both\"" | "\"summary\""
    sortMember ::= "\"sort\"" ws ":" ws sortValue
    sortValue ::= "\"date_desc\"" | "\"amount_desc\""
    inheritMember ::= "\"inherit\"" ws ":" ws boolValue
    boolValue ::= "true" | "false"
    value ::= object | array | string | number | boolValue | "null"
    object ::= "{" ws (member (ws "," ws member)*)? ws "}"
    array ::= "[" ws (value (ws "," ws value)*)? ws "]"
    string ::= "\"" ( [^"\\\x7F\x00-\x1F] | "\\" ( ["\\/bfnrt] | "u" [0-9a-fA-F]{4} ) )* "\""
    number ::= "-"? ("0" | [1-9] [0-9]*) ("." [0-9]+)? ([eE] [+-]? [0-9]+)?
    ws ::= [ \t\n\r]*
    """#

    /// 解析失败后带语法的短重试补充指令。
    static let retryInstruction = """
    上一次输出不是合法的意图 JSON，无法解析。请只输出一个完整、合法的 JSON 对象 {"operations":[...]}，不要 Markdown 代码块、解释或思考。每个操作对象第一个字段必须是 type；字段名与取值必须严格按上方定义，无法确定的可选字段直接省略。
    """
}
