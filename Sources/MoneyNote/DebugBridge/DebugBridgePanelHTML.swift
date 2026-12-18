#if DEBUG
import Foundation

enum DebugBridgePanelHTML {
    static func document() -> String {
        #"""
        <!doctype html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
          <meta name="color-scheme" content="light dark">
          <title>MoneyNote 调试面板</title>
          <style>
            :root {
              --bg:#f5f5f7; --panel:#fff; --panel-2:#f9f9fb; --text:#161617; --muted:#6e6e73;
              --line:#e2e2e7; --accent:#0a84ff; --good:#30a14e; --warn:#d97706; --bad:#d70015;
              --code:#f1f1f4; --shadow:0 10px 32px rgba(0,0,0,.07);
            }
            @media (prefers-color-scheme: dark) {
              :root {
                --bg:#000; --panel:#1c1c1e; --panel-2:#252527; --text:#f5f5f7; --muted:#98989d;
                --line:#38383a; --accent:#0a84ff; --good:#32d74b; --warn:#ff9f0a; --bad:#ff453a;
                --code:#111113; --shadow:0 12px 36px rgba(0,0,0,.35);
              }
            }
            * { box-sizing:border-box; }
            html { color-scheme:light dark; }
            body {
              margin:0; background:var(--bg); color:var(--text);
              font:14px/1.45 -apple-system,BlinkMacSystemFont,"SF Pro Text","Segoe UI",sans-serif;
            }
            button, select, input { font:inherit; }
            button {
              border:1px solid var(--line); background:var(--panel); color:var(--text);
              border-radius:10px; padding:7px 11px; cursor:pointer;
            }
            button:hover { border-color:var(--accent); }
            button.active { background:var(--accent); border-color:var(--accent); color:#fff; }
            .topbar {
              position:sticky; top:0; z-index:10; display:flex; align-items:center; gap:12px;
              flex-wrap:wrap; padding:12px 18px; border-bottom:1px solid var(--line);
              background:color-mix(in srgb,var(--bg) 86%,transparent); backdrop-filter:blur(18px);
            }
            .brand { font-size:17px; font-weight:750; letter-spacing:-.02em; margin-right:auto; }
            .brand small { color:var(--muted); font-weight:500; margin-left:7px; }
            .pill {
              display:inline-flex; align-items:center; gap:6px; border-radius:999px;
              padding:5px 9px; background:var(--panel); border:1px solid var(--line);
              font-size:12px; color:var(--muted);
            }
            .dot { width:7px; height:7px; border-radius:50%; background:var(--good); }
            .dot.off { background:var(--bad); }
            main { max-width:1500px; margin:0 auto; padding:18px; display:grid; gap:16px; }
            .card {
              background:var(--panel); border:1px solid var(--line); border-radius:18px;
              box-shadow:var(--shadow); overflow:hidden;
            }
            .card-head {
              display:flex; align-items:center; gap:10px; flex-wrap:wrap;
              padding:13px 15px; border-bottom:1px solid var(--line);
            }
            .card-head h2 { margin:0 auto 0 0; font-size:15px; }
            .card-body { padding:14px 15px; }
            .stats { display:grid; grid-template-columns:repeat(4,minmax(150px,1fr)); gap:10px; }
            .stat { padding:13px; border:1px solid var(--line); border-radius:14px; background:var(--panel-2); min-width:0; }
            .stat .label { color:var(--muted); font-size:12px; }
            .stat .value { margin-top:4px; font-size:19px; font-weight:720; letter-spacing:-.02em; overflow-wrap:anywhere; }
            .stat .detail { margin-top:3px; color:var(--muted); font-size:12px; overflow-wrap:anywhere; }
            .warnings:empty { display:none; }
            .warning { padding:10px 12px; border-radius:12px; background:color-mix(in srgb,var(--bad) 12%,var(--panel)); color:var(--bad); border:1px solid color-mix(in srgb,var(--bad) 28%,var(--line)); }
            .layout { display:grid; grid-template-columns:minmax(300px,.9fr) minmax(360px,1.1fr); gap:16px; }
            .screen-wrap { background:#0b0b0c; display:grid; place-items:center; min-height:360px; position:relative; }
            #screen { display:block; width:100%; height:auto; max-height:76vh; object-fit:contain; }
            .screen-meta { display:flex; justify-content:space-between; gap:8px; color:var(--muted); font-size:12px; padding:8px 12px; border-top:1px solid var(--line); }
            .tx-list, .model-list { display:grid; gap:8px; }
            .tx {
              display:grid; grid-template-columns:78px minmax(0,1fr) auto; gap:10px; align-items:center;
              padding:9px 10px; border-radius:11px; background:var(--panel-2);
            }
            .tx-date, .muted { color:var(--muted); font-size:12px; }
            .tx-main { min-width:0; }
            .tx-merchant { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; font-weight:600; }
            .tx-amount { font-variant-numeric:tabular-nums; font-weight:700; }
            .tx-amount.income { color:var(--good); }
            .tx-amount.expense { color:var(--bad); }
            .models { display:flex; flex-wrap:wrap; gap:7px; }
            .model { padding:6px 9px; border-radius:10px; border:1px solid var(--line); background:var(--panel-2); font-size:12px; }
            .model.ready { border-color:color-mix(in srgb,var(--good) 45%,var(--line)); }
            .filters { display:flex; gap:8px; flex-wrap:wrap; align-items:center; }
            .filters input, .filters select {
              border:1px solid var(--line); border-radius:9px; background:var(--panel); color:var(--text); padding:7px 9px;
            }
            .filters input { min-width:min(260px,70vw); }
            .log-list, .trace-list { display:grid; gap:7px; max-height:58vh; overflow:auto; }
            .log {
              display:grid; grid-template-columns:82px 64px minmax(0,1fr); gap:9px;
              padding:8px 10px; border-radius:10px; background:var(--panel-2); align-items:start;
            }
            .log-time { color:var(--muted); font-size:11px; font-variant-numeric:tabular-nums; }
            .log-meta { font-size:11px; color:var(--muted); overflow-wrap:anywhere; }
            .log-message { white-space:pre-wrap; overflow-wrap:anywhere; }
            .level-error .log-meta { color:var(--bad); }
            .level-warn .log-meta { color:var(--warn); }
            details.trace {
              border:1px solid var(--line); border-radius:12px; background:var(--panel-2); overflow:hidden;
            }
            details.trace summary {
              display:flex; align-items:center; gap:8px; flex-wrap:wrap; cursor:pointer; padding:10px 12px; list-style:none;
            }
            details.trace summary::-webkit-details-marker { display:none; }
            .trace-title { font-weight:680; margin-right:auto; }
            .badge { font-size:11px; border-radius:999px; padding:2px 7px; background:var(--code); color:var(--muted); }
            .badge.ok { color:var(--good); }
            .badge.succeeded { color:var(--good); }
            .badge.cancelled, .badge.unavailable { color:var(--warn); }
            .badge.failed { color:var(--bad); }
            .badge.running { color:var(--accent); }
            .trace-body { padding:0 12px 12px; display:grid; gap:9px; }
            .metric-row { display:flex; flex-wrap:wrap; gap:6px 14px; color:var(--muted); font-size:12px; }
            pre {
              margin:0; padding:10px; border-radius:10px; background:var(--code);
              white-space:pre-wrap; overflow-wrap:anywhere; max-height:360px; overflow:auto;
              font:12px/1.5 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;
            }
            .section-label { font-size:11px; font-weight:700; color:var(--muted); text-transform:uppercase; letter-spacing:.04em; margin-bottom:4px; }
            .empty { color:var(--muted); text-align:center; padding:26px 12px; }
            .privacy { color:var(--muted); font-size:12px; }
            @media (max-width:900px) {
              .stats { grid-template-columns:repeat(2,minmax(120px,1fr)); }
              .layout { grid-template-columns:1fr; }
            }
            @media (max-width:560px) {
              main { padding:10px; gap:11px; }
              .topbar { padding:10px 11px; }
              .brand small { display:none; }
              .stats { grid-template-columns:1fr 1fr; }
              .log { grid-template-columns:64px minmax(0,1fr); }
              .log-meta { grid-column:2; }
              .log-message { grid-column:1 / -1; }
            }
          </style>
        </head>
        <body>
          <header class="topbar">
            <div class="brand">MoneyNote Debug <small>只读真机调试桥</small></div>
            <span class="pill"><span id="live-dot" class="dot"></span><span id="live-text">连接中</span></span>
            <button id="raw-toggle" type="button">显示原始 AI 内容</button>
            <button id="pause-toggle" type="button">暂停刷新</button>
            <button id="refresh-button" type="button">立即刷新</button>
          </header>
          <main>
            <div id="warnings" class="warnings"></div>
            <section class="stats" id="stats"></section>
            <section class="layout">
              <article class="card">
                <div class="card-head">
                  <h2>当前界面</h2>
                  <span id="screen-state" class="muted">等待截图</span>
                </div>
                <div class="screen-wrap"><img id="screen" alt="MoneyNote 当前界面"></div>
                <div class="screen-meta"><span>仅捕获 MoneyNote 可见窗口</span><span id="screen-time">—</span></div>
              </article>
              <article class="card">
                <div class="card-head">
                  <h2>账本与模型</h2>
                  <span id="book-name" class="pill">—</span>
                </div>
                <div class="card-body">
                  <div class="section-label">当前账本最近流水</div>
                  <div id="transactions" class="tx-list"></div>
                  <div class="section-label" style="margin-top:15px">离线模型</div>
                  <div id="models" class="models"></div>
                </div>
              </article>
            </section>
            <article class="card">
              <div class="card-head">
                <h2>诊断日志</h2>
                <div class="filters">
                  <select id="level-filter" aria-label="日志级别">
                    <option value="">全部级别</option><option>调试</option><option>信息</option><option>警告</option><option>错误</option>
                  </select>
                  <select id="category-filter" aria-label="日志分类">
                    <option value="">全部分类</option><option>启动</option><option>数据</option><option>设置</option>
                    <option>AI 识别</option><option>模型下载</option><option>导入导出</option><option>错误</option>
                  </select>
                  <input id="log-search" type="search" placeholder="搜索消息或标签">
                </div>
              </div>
              <div class="card-body">
                <div id="logs" class="log-list"><div class="empty">加载中…</div></div>
              </div>
            </article>
            <article class="card">
              <div class="card-head">
                <h2>AI 调用追踪</h2>
                <span id="trace-meta" class="muted">—</span>
              </div>
              <div class="card-body">
                <div id="traces" class="trace-list"><div class="empty">加载中…</div></div>
              </div>
            </article>
            <p class="privacy">本页面只读，不提供任何账本写入接口。截图、日志和账本摘要可能包含真实消费信息；进入后台后设备端监听会暂停，回到 MoneyNote 后恢复，关闭调试桥后令牌失效。</p>
          </main>
          <script>
            const POLL_MS = 1500;
            const MAX_LOGS = 500;
            const state = {
              paused: false, raw: false, busy: false, timer: null,
              logCursor: null, logRaw: false, logs: [], trace: null, eventSource: null
            };
            const byId = (id) => document.getElementById(id);
            const formatTime = (value) => {
              if (!value) return "—";
              const date = typeof value === "number" ? new Date(value) : new Date(value);
              if (Number.isNaN(date.getTime())) return String(value);
              return date.toLocaleTimeString("zh-CN", { hour12: false });
            };
            const money = (cents) => {
              const sign = Number(cents) < 0 ? "-" : "";
              return sign + "¥" + (Math.abs(Number(cents) || 0) / 100).toFixed(2);
            };
            const make = (tag, className, text) => {
              const node = document.createElement(tag);
              if (className) node.className = className;
              if (text !== undefined && text !== null) node.textContent = String(text);
              return node;
            };
            const clear = (node) => { while (node.firstChild) node.removeChild(node.firstChild); };

            async function getJSON(url) {
              const response = await fetch(url, { cache: "no-store", credentials: "same-origin" });
              if (response.status === 401) {
                location.reload();
                throw new Error("unauthorized");
              }
              if (!response.ok) throw new Error("HTTP " + response.status);
              return response.json();
            }

            function setConnection(ok, text) {
              byId("live-dot").className = "dot" + (ok ? "" : " off");
              byId("live-text").textContent = text;
            }

            function addStat(label, value, detail) {
              const node = make("div", "stat");
              node.append(make("div", "label", label), make("div", "value", value));
              if (detail) node.append(make("div", "detail", detail));
              byId("stats").append(node);
            }

            function renderWarnings(payload) {
              const box = byId("warnings");
              clear(box);
              const messages = [];
              if (payload.bridge.lastError) messages.push(payload.bridge.lastError);
              if (payload.ledger.persistenceIssue) messages.push(payload.ledger.persistenceIssue);
              if (payload.scenePhase !== "active") messages.push("MoneyNote 当前不处于 active 状态，截图会暂时不可用。");
              messages.forEach((message) => box.append(make("div", "warning", message)));
            }

            function renderState(payload) {
              renderWarnings(payload);
              const stats = byId("stats");
              clear(stats);
              const book = payload.ledger.currentBook;
              addStat("当前页面", payload.currentPage, payload.app.deviceModel + " · " + payload.app.operatingSystem);
              addStat("账本修订", "#" + payload.revision, "当前账本 " + book.name);
              addStat("交易", payload.ledger.transactionCount + " 笔", "收入 " + money(book.incomeCents) + " · 支出 " + money(book.expenseCents));
              addStat("AI 状态", payload.ai.assistantRunning ? "运行中" : "空闲",
                (payload.ai.thinkingMode ? "深度思考" : "快速") +
                " · " + (payload.ai.loadedModelName || payload.ai.selectedModelName || "未加载模型"));
              addStat("保存状态", payload.ledger.hasUnsavedChanges ? "待保存" : "已同步",
                "预算 " + payload.ledger.budgetCount + " · 周期 " + payload.ledger.recurringRuleCount);
              addStat("AI 追踪", "#" + payload.ai.traceRevision,
                payload.ai.currentTaskStatus ? "任务 " + payload.ai.currentTaskStatus : "无运行任务");
              addStat("模型下载", payload.ai.models.filter((model) => model.ready).length + " / " + payload.ai.models.length,
                payload.bridge.listening ? "桥监听 " + payload.bridge.port : "桥已停止");
              addStat("云端配置", payload.settings.cloudKeyConfigured ? "Key 已配置" : "未配置 Key",
                payload.settings.cloudModel || "—");

              byId("book-name").textContent = book.name + " · " + book.currency;
              renderTransactions(payload.ledger);
              renderModels(payload.ai.models, payload.ai.loadedModelID);
            }

            function renderTransactions(ledger) {
              const container = byId("transactions");
              clear(container);
              if (!ledger.recentTransactions.length) {
                container.append(make("div", "empty", "当前账本暂无交易"));
                return;
              }
              ledger.recentTransactions.forEach((item) => {
                const row = make("div", "tx");
                row.append(make("div", "tx-date", item.date));
                const title = make("div", "tx-merchant", item.merchant || item.productName || item.note || "未命名交易");
                const subParts = [item.categoryName || item.categoryId, item.accountName || item.accountId || "未设账户"];
                if (item.location) subParts.push(item.location);
                const main = make("div", "tx-main");
                main.append(title, make("div", "muted", subParts.join(" · ")));
                row.append(main);
                const prefix = item.type === "income" ? "+" : item.type === "expense" ? "-" : "";
                const amount = make("div", "tx-amount " + item.type, prefix + money(item.amountCents));
                row.append(amount);
                container.append(row);
              });
              if (ledger.transactionsTruncated) {
                container.append(make("div", "muted", "仅展示当前账本最近 " + ledger.recentTransactions.length + " 笔"));
              }
            }

            function renderModels(models, loadedID) {
              const container = byId("models");
              clear(container);
              models.forEach((model) => {
                const status = model.ready ? "可用" : model.status === "downloading"
                  ? Math.round((model.progress || 0) * 100) + "%"
                  : model.status;
                const label = (model.id === loadedID ? "● " : "") + model.name + " · " + status;
                container.append(make("span", "model" + (model.ready ? " ready" : ""), label));
              });
            }

            function renderLogs() {
              const container = byId("logs");
              const level = byId("level-filter").value;
              const category = byId("category-filter").value;
              const query = byId("log-search").value.trim().toLowerCase();
              const filtered = state.logs.filter((entry) => {
                if (level && entry.level !== level) return false;
                if (category && entry.category !== category) return false;
                if (query && !(entry.tag + "\n" + entry.message).toLowerCase().includes(query)) return false;
                return true;
              }).slice().reverse();
              clear(container);
              if (!filtered.length) {
                container.append(make("div", "empty", "没有符合条件的日志"));
                return;
              }
              filtered.forEach((entry) => {
                const row = make("div", "log level-" + (entry.level === "错误" ? "error" : entry.level === "警告" ? "warn" : "info"));
                row.append(make("div", "log-time", formatTime(entry.timeMilliseconds)));
                row.append(make("div", "log-meta", entry.level + " · " + entry.category + " · " + entry.tag));
                row.append(make("div", "log-message", entry.message));
                container.append(row);
              });
            }

            function renderTraces(snapshot) {
              const container = byId("traces");
              clear(container);
              byId("trace-meta").textContent = "修订 #" + snapshot.revision + " · " + snapshot.records.length + " 条";
              if (!snapshot.records.length) {
                container.append(make("div", "empty", "还没有结构化 AI 调用记录"));
                return;
              }
              snapshot.records.forEach((record) => {
                const details = make("details", "trace");
                const summary = make("summary");
                summary.append(
                  make("span", "trace-title", (record.modelID || "未标模型") + " · " + record.kind),
                  make("span", "badge " + record.status, record.status),
                  make("span", "badge", record.durationMilliseconds == null
                    ? record.stage
                    : Math.round(record.durationMilliseconds) + " ms")
                );
                details.append(summary);
                const body = make("div", "trace-body");
                const metrics = make("div", "metric-row");
                metrics.append(
                  make("span", "", "阶段 " + record.stage),
                  make("span", "", "开始 " + formatTime(record.startedAt)),
                  make("span", "", "首 token " + formatTime(record.firstTokenAt)),
                  make("span", "", "解析 " + (record.parsedCount == null ? "—" : record.parsedCount))
                );
                body.append(metrics);
                if (record.error) body.append(make("pre", "", "错误：" + record.error));
                const contentLabels = [
                  ["rawOutput", "原始输出", record.rawOutputLength],
                  ["thinking", "思考文本", record.thinkingLength],
                  ["ocrText", "OCR 文本", record.ocrTextLength]
                ];
                contentLabels.forEach(([key, label, length]) => {
                  if (record[key]) {
                    body.append(make("div", "section-label", label));
                    body.append(make("pre", "", record[key]));
                  } else if (length) {
                    body.append(make("div", "muted", label + "：" + length + " 字（当前为安全模式）"));
                  }
                });
                if (record.stages && record.stages.length) {
                  body.append(make("div", "section-label", "阶段耗时"));
                  body.append(make("pre", "", record.stages.map((stage) =>
                    stage.stage + "  " + (stage.durationMilliseconds == null ? "运行中" : Math.round(stage.durationMilliseconds) + " ms")
                  ).join("\n")));
                }
                details.append(body);
                container.append(details);
              });
            }

            async function refresh() {
              if (state.busy || state.paused || document.hidden) return;
              state.busy = true;
              try {
                const [snapshot, telemetry] = await Promise.all([
                  getJSON("/api/state"),
                  getJSON("/api/telemetry" + (state.raw ? "?raw=1" : ""))
                ]);
                if (state.logRaw !== state.raw || state.logCursor == null) {
                  state.logs = [];
                  state.logCursor = null;
                  state.logRaw = state.raw;
                }
                const query = new URLSearchParams({ raw: state.raw ? "1" : "0" });
                if (state.logCursor != null) query.set("since", String(state.logCursor));
                const logPayload = await getJSON("/api/logs?" + query.toString());
                state.logCursor = logPayload.cursorMilliseconds;
                state.logs.push(...logPayload.entries);
                if (state.logs.length > MAX_LOGS) state.logs = state.logs.slice(-MAX_LOGS);
                renderState(snapshot);
                renderLogs();
                renderTraces(telemetry);
                const image = byId("screen");
                image.src = "/api/screen.jpg?ts=" + Date.now();
                byId("screen-state").textContent = snapshot.scenePhase === "active" ? "实时界面" : "App 非活跃";
                byId("screen-time").textContent = "刷新于 " + new Date().toLocaleTimeString("zh-CN", { hour12: false });
                setConnection(true, state.paused ? "已暂停" : "在线");
              } catch (error) {
                setConnection(false, "离线 / 重试中");
                byId("screen-state").textContent = "截图不可用";
              } finally {
                state.busy = false;
              }
            }

            function schedule() {
              clearTimeout(state.timer);
              if (!state.paused) {
                state.timer = setTimeout(async () => {
                  await refresh();
                  schedule();
                }, POLL_MS);
              }
            }

            function connectEvents() {
              if (!("EventSource" in window)) return;
              if (state.eventSource) state.eventSource.close();
              state.eventSource = new EventSource("/api/events?since=0");
              state.eventSource.onmessage = () => {
                if (!state.paused) {
                  clearTimeout(state.timer);
                  refresh().finally(schedule);
                }
              };
            }

            byId("pause-toggle").addEventListener("click", (event) => {
              state.paused = !state.paused;
              event.currentTarget.classList.toggle("active", state.paused);
              event.currentTarget.textContent = state.paused ? "继续刷新" : "暂停刷新";
              setConnection(!state.paused, state.paused ? "已暂停" : "在线");
              if (!state.paused) refresh().finally(schedule);
            });
            byId("raw-toggle").addEventListener("click", (event) => {
              state.raw = !state.raw;
              event.currentTarget.classList.toggle("active", state.raw);
              event.currentTarget.textContent = state.raw ? "已显示原始内容" : "显示原始 AI 内容";
              state.logCursor = null;
              state.logs = [];
              if (!state.paused) refresh();
            });
            byId("refresh-button").addEventListener("click", () => refresh());
            byId("level-filter").addEventListener("change", renderLogs);
            byId("category-filter").addEventListener("change", renderLogs);
            byId("log-search").addEventListener("input", renderLogs);
            document.addEventListener("visibilitychange", () => {
              if (!document.hidden && !state.paused) refresh().finally(schedule);
            });
            window.addEventListener("beforeunload", () => {
              if (state.eventSource) state.eventSource.close();
            });
            refresh().finally(() => {
              schedule();
              connectEvents();
            });
          </script>
        </body>
        </html>
        """#
    }
}
#endif
