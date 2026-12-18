#if DEBUG
import Foundation

enum DebugBridgeAuthPage {
    static func login(error: String? = nil) -> String {
        let errorBlock: String
        if let error, !error.isEmpty {
            errorBlock = """
            <p class="error" role="alert">\(escape(error))</p>
            """
        } else {
            errorBlock = ""
        }

        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
          <title>MoneyNote 调试桥</title>
          <style>
            :root { color-scheme: light dark; --bg:#f2f2f7; --card:#fff; --text:#111; --muted:#6b6b70; --accent:#0a84ff; --error:#d70015; --line:#d1d1d6; }
            @media (prefers-color-scheme: dark) { :root { --bg:#000; --card:#1c1c1e; --text:#f5f5f7; --muted:#98989d; --accent:#0a84ff; --error:#ff453a; --line:#38383a; } }
            * { box-sizing: border-box; }
            body { margin:0; min-height:100vh; display:grid; place-items:center; padding:24px; background:var(--bg); color:var(--text); font: -apple-system,BlinkMacSystemFont,"SF Pro Text","Segoe UI",sans-serif; }
            main { width:min(420px,100%); background:var(--card); border-radius:22px; padding:28px; box-shadow:0 18px 60px rgba(0,0,0,.16); }
            .icon { width:52px; height:52px; border-radius:15px; display:grid; place-items:center; background:var(--accent); color:white; font-size:28px; margin-bottom:18px; }
            h1 { margin:0 0 8px; font-size:24px; letter-spacing:-.02em; }
            p { margin:0 0 18px; color:var(--muted); line-height:1.5; }
            label { display:block; margin-bottom:8px; font-size:14px; font-weight:600; }
            input { width:100%; border:1px solid var(--line); border-radius:12px; padding:12px 14px; font:inherit; background:transparent; color:inherit; }
            button { width:100%; margin-top:14px; border:0; border-radius:12px; padding:13px 16px; background:var(--accent); color:white; font:600 16px/1 inherit; cursor:pointer; }
            .error { color:var(--error); margin:12px 0 0; }
            .note { margin:18px 0 0; font-size:13px; }
          </style>
        </head>
        <body>
          <main>
            <div class="icon">⌁</div>
            <h1>MoneyNote 调试桥</h1>
            <p>输入 App「设置 → 调试桥」中显示的本次会话令牌。</p>
            <form method="post" action="/session" autocomplete="off">
              <label for="token">会话令牌</label>
              <input id="token" name="token" type="password" required autofocus autocapitalize="off" autocomplete="off" spellcheck="false" placeholder="粘贴 64 位令牌">
              <button type="submit">连接调试面板</button>
            </form>
            \(errorBlock)
            <p class="note">令牌在每次开启调试桥时生成，同一次开启期间保持不变。此页面只接收令牌，不展示账本、日志或截图。</p>
          </main>
        </body>
        </html>
        """
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
#endif
