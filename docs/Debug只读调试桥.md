# Debug 只读调试桥

MoneyNote 的 Debug 构建内置一个默认关闭的 Loopback HTTP 调试桥，用于在
Windows 浏览器中查看真机当前界面、账本摘要、诊断日志和 AI 调用过程。
ZContainer / LiveContainer 中的 Guest App 也由同一份 MoneyNote 进程运行，
因此不需要读取容器沙盒，也不需要重新签名或开放局域网监听。

## 使用

1. 安装 Debug 版 `xtool/MoneyNote.ipa`，打开 MoneyNote。
2. 进入「设置 → 调试桥」，开启「启用只读调试桥」。
3. 页面会显示面板地址、本次会话令牌和转发命令。默认设备端口为 `8765`；
   冲突时会自动使用后续端口。
4. 在已识别 iPhone、且已安装 `iproxy` 的 Windows / WSL 终端启动 USB 转发：

   ```powershell
   iproxy -s 127.0.0.1 -u <iPhone-UDID> 8765:8765
   ```

   本项目当前 WSL 环境已经安装 `iproxy`，也可以在 PowerShell 中直接运行：

   ```powershell
   & .\scripts\start_debug_bridge_iproxy.ps1
   ```

   若 App 显示的是其他设备端口，把命令中冒号后的端口改成页面显示的端口。

5. Windows 浏览器打开 `http://127.0.0.1:8765/`，输入 App 中显示的本次令牌。
6. 面板每 1.5 秒刷新状态、日志、AI 追踪和按需截图，也可暂停刷新或显式
   显示脱敏后的模型原始输出、思考文本和 OCR 文本。

WSL 只有在 USB 设备已经挂入 WSL 后才能使用 `iproxy`：

```powershell
usbipd list
usbipd attach --wsl --busid <BUSID>
```

也可直接在 Windows 使用兼容的 `iproxy`，避免 WSL 的 USB 挂载步骤。

## 生命周期与安全边界

- 所有源码位于 `#if DEBUG`，Release 构建不会包含监听器和调试路由。
- 服务使用 POSIX IPv4 socket 明确绑定 `127.0.0.1`，不存在 `0.0.0.0` 回退。
- 每次开启调试桥生成 256-bit 随机令牌，通过登录页换取
  `HttpOnly; SameSite=Strict` Cookie；也支持 Bearer 头供本机脚本使用。
- 同一次开启期间，切到其他 App 复制令牌再回到 MoneyNote 会复用原令牌；
  关闭后重新启用或重启 App 才会轮换。每次恢复监听仍会更换 Cookie 会话密钥。
- URL 查询参数不接受令牌，接口关闭 CORS，并限制请求头、请求体、连接数和超时。
- 页面和业务接口只读，没有任何账本写入端点。
- 进入后台时立即停止监听并断开现有连接；回到前台且开关仍开启时恢复监听并继续使用同一令牌。
- 监听期间仅抑制自动锁屏，退出监听后恢复系统原值。
- 状态接口使用字段白名单，不返回云端 API Key、Base URL、证书或文件绝对路径。
  日志、OCR、模型原文和交易摘要仍属于敏感内容，只允许在本人电脑上查看。

## 接口

| 路径 | 说明 |
| --- | --- |
| `GET /` | 未登录显示登录页，登录后显示自包含调试面板 |
| `POST /session` | 用令牌换取本次会话 Cookie，不执行任何账本操作 |
| `GET /api/health` | 无需鉴权的最小存活探针 |
| `GET /api/state` | 页面、账本摘要、最近流水、AI 和模型状态 |
| `GET /api/logs` | 诊断日志，支持 `since` 毫秒游标和 `raw=1` |
| `GET /api/telemetry` | 结构化 AI 阶段、首 token、耗时、解析结果，支持 `raw=1` |
| `GET /api/screen.jpg` | 当前 MoneyNote 可见窗口截图，按需抓取并缓存约 1 秒 |
| `GET /api/events` | SSE 状态变更通知，面板仍保留轮询作为兜底 |

## 截图限制

调试桥只能捕获 MoneyNote 自己的可见 `UIWindow`。系统相册选择器、相机、
权限弹窗、部分键盘、系统控制中心和第三方覆盖层不会出现在截图中；Liquid Glass
或 Metal 层也应在目标机型上实际检查。

## 排查

- `ideviceinfo -k UniqueDeviceID` 应返回设备 UDID。
- `xtool devices` 应显示 `iPhone [usb]`。
- 先请求 `http://127.0.0.1:8765/api/health`，确认转发链路，再登录面板。
- 若面板离线，确认 MoneyNote 仍在前台且调试桥开关已开启；切到其他 App
  或锁屏后服务会按设计停止。
