<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="ZMeter — macOS 菜单栏应用，实时跟踪所有 AI 编程 Agent 的 token 消耗与订阅配额">
</p>

<p align="center">
  <img src="./assets/readme/dashboard.png" width="400" alt="ZMeter 仪表盘：正在工作的 Agent、今日 token 汇总与配额、近 30 天堆叠图、模型用量排行">
</p>

## 这是什么

ZMeter 是一枚 macOS 菜单栏图标：**外环 5 小时 Session 配额、内环 Weekly 配额**，旁边是今日 token 总量；点开是一块 SwiftUI 仪表盘，把**所有 AI 编程 Agent** 的消耗放进同一个视图。

数据层是 [tokscale](https://github.com/junhoyeo/tokscale)——它自动扫描各 Agent 写在本地的会话数据（如 `~/.zcode/cli/db/db.sqlite`、`~/.claude/projects/`、`~/.hermes/state.db`）。ZMeter 是薄薄一层 AppKit + SwiftUI 壳：定时调 `tokscale graph` 拿 JSON 渲染，自己不做解析、跟随上游；但 tokscale 不识别的三个格式由 ZMeter 自建增量 reader 直接补齐（见[数据源](#数据源)）。

订阅配额依托 tokscale 的多 provider 订阅查询——菜单栏双环聚焦智谱 GLM Coding Plan，仪表盘与悬停同时展示其他已登录 provider（如 GitHub Copilot）的余量（详见[订阅配额](#订阅配额)）。

<p align="center">
  <img src="./assets/readme/dataflow.svg" width="100%" alt="数据流：各 Agent 本地会话数据与 ZMeter 自建 Reader 汇入仪表盘">
</p>

## 功能

**菜单栏**

- 双环（电池同款黑白灰）：外环 Z.ai 5h Session、内环 Weekly 配额余量；右侧今日 token 数字，宽度自适应内容
- 悬停提示含完整细节：各 Agent 今日消耗、Session/Weekly 配额与重置时间
- 左键弹出仪表盘，右键菜单：Refresh / Launch at Login / Open TUI / Quit

**仪表盘**（SwiftUI popover，界面语言跟随系统）

- **正在工作**：15 分钟内有活动的 Agent 及当前模型；AutoClaw 以 lastActivity/lastWrite 双信号判定，长工具调用期不漏判；T3 Code / OpenChamber 作为宿主出现，行内列出挂载的 agent 与模型
- **今日 hero 卡**：in · out · cache 分项、今日总 token、配额行（`5h 76% · resets 00:49   weekly 54% · resets 11/4`）
- **近 30 天堆叠卡**：Model / Agent 两维度切换（图例与堆叠柱联动），Top 8 + `+N` 可展开，悬停看当日明细
- **模型排行**：30 天窗口按用量排序，五段语义色条（in 蓝 / out 绿 / cache 橙 / cacheW 紫 / reason 粉），悬停看分项与使用方 Agent
- **订阅费用**：按 Agent 自行录入订阅价格（支持 `¥` / `$`、月付 / 年付及负数出租收益，自动折合月度/年度净总计），本地 `UserDefaults` 持久化
- Week / Month 汇总行；面板超限时中部可滚动，刷新栏与工具栏钉住

**月报与年报导出**

- 每个自然月 / 自然年一张 PNG 报表卡：用量汇总、按 Agent 每日/每月堆叠图、Agent 明细表、模型排行与用户订阅费用汇总（固定浅色 2x 渲染）
- 或一份覆盖全部月份 / 年份的 CSV（UTF-8 BOM + CRLF，Excel 直接打开）：汇总 / 按 Agent / Agent×模型 三个分区

**其他**

- **节能调度**：AC 供电 60s / 电池 180s，面板空闲再退避 3×，定时器带 25% tolerance；打开面板时数据超过 15 秒旧则先刷
- 31 个客户端官方图标（SVG 矢量优先），统一渲染为圆形容器；无资产的回退本机 app 图标或品牌色首字母盘

## 数据源

| 来源 | 采集方式 |
| --- | --- |
| tokscale 支持的客户端 | 自动发现（ZCode/GLM、Claude Code、Codex、OpenCode、Hermes、Oh My Pi、Antigravity CLI、Cline、Kimi 等） |
| AutoClaw | 字节偏移增量解析 `~/Library/Application Support/AutoClaw*/accounts/*/runtime/traces/**/*.jsonl` 的用量行，持久化本地索引缓存 |
| DevEco（鸿蒙开发智能体） | 直读 `~/.local/share/deveco/deveco.db`：先按 session 水印增量，只重算有变化的会话，空闲开销接近零 |
| Antigravity Desktop / IDE | 纯本地只读、字节偏移增量解析 `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl`（按历史 `tokscale` `manifest.json` 水印去重与续聊补采，只读 `conversation_summaries.db` 判断活跃状态） |
| omp → Antigravity 路由 | 解析 `~/.omp/agent/sessions/**.jsonl`，拆出独立 `antigravity/<模型>` 条目并按比例扣减原模型 |
| 宿主工具（T3 Code / OpenChamber） | 跟踪挂载的 agent 及其当前模型：T3 读 `~/.t3/userdata/statev2.sqlite` 的 provider 会话与轮次，并把 tokscale 看不见的 provider（antigravity 系/glm/qwen/qoder）的每轮 `turnTokenUsage` 按天×模型以 t3 client 合入统计，claude/opencode/codebuddy 等 tokscale 已计的跳过、零双计；OpenChamber 读 opencode `session_v2` 的活跃会话模型 |

AutoClaw / DevEco / Antigravity Desktop 的用量以对应 client 注入，今日/周/月、Agent 图例、30 天堆叠与模型榜全部自动生效。

## 订阅配额

菜单栏双环可视化的是**订阅套餐配额**：外环 Z.ai GLM Coding Plan 的 5 小时 Session 余量、内环 Weekly 余量，悬停可见重置时间。Z.ai 等来源来自 `tokscale usage`（网络请求，独立缓存 5 分钟），API key 优先取环境变量 `GLM_API_KEY`，否则自动读 zcode 的 `~/.zcode/cli/config.json`（`model.main.apiKey`），零配置可用；Google One / Antigravity 的 5 小时与 Weekly 配额通过官方 `agy usage --json` 获取（同样受 5 分钟缓存节流）。

tokscale 数据层原生支持多家订阅套餐的配额查询，`tokscale usage --json` 会一并返回（以 tokscale 4.17.0 为准，跟随上游新增）：

| Provider | 配额接口 | 认证 |
| --- | --- | --- |
| Z.ai / 智谱 GLM | `subscription/list` + `usage/quota/limit` | `GLM_API_KEY` / `ZAI_API_KEY` |
| Anthropic Claude | `api.anthropic.com/api/oauth/usage` | Claude OAuth 登录态 |
| OpenAI Codex | `chatgpt.com/.../wham/usage` + rate-limit | ChatGPT OAuth |
| GitHub Copilot | `copilot_internal/user` | GitHub 凭据 |
| Kimi | `coding/v1/usages` | 登录态 |
| MiniMax | `coding_plan/remains` | 登录态 |
| Amp / Grok / Sakana | balance / subscriptions / billing | 各自凭据 |

ZMeter 当前**只接入智谱一家**——为个人使用刻意收窄；其余 provider 的数据已在上游返回中，壳层过滤后未渲染。要扩展第二家，改动点有两处：`QuotaParser`（`GraphJSON.swift`，加 provider 分支）与 `StatusBar`（双环的 5h Session / Weekly 结构是智谱配额专属映射，Claude 是 5h 块窗口、Codex 是 credit 重置窗口，环语义需 per-provider 重定义）。

## 安装

从 [Releases](https://github.com/Henri3s/ZMeter/releases) 下载 `ZMeter.app.zip` 解压即用（ad-hoc 签名、未公证：首次打开被 Gatekeeper 拦截时**右键 → 打开**，或执行 `xattr -dr com.apple.quarantine ZMeter.app`）。

下载后可连同 `SHA256SUMS.txt` 一并校验文件完整性与构建溯源（provenance attestation）：

```bash
# 校验 SHA-256 摘要
shasum -a 256 -c SHA256SUMS.txt

# 校验 GitHub 构建溯源证明（需安装 GitHub CLI）
gh attestation verify ZMeter.app.zip --repo lovgeb/ZMeter
```

依赖 [tokscale](https://github.com/junhoyeo/tokscale)：

```bash
npm install -g tokscale
```

GUI 应用拿不到 shell 的 PATH：ZMeter 首次启动通过 `zsh -l -c "command -v tokscale"` 定位本地 `tokscale` 二进制并缓存到 `UserDefaults`；需要本地已安装 `tokscale`（缺失时会提示通过 `npm install -g tokscale` 安装）。

## 构建与运行

```bash
make bundle   # swift build -c release + 打包成 .build/ZMeter.app（ad-hoc 签名）
make run      # 打包并启动
swift test    # 运行单元测试
```

要求 macOS 13+。

### 调试

```bash
ZMETER_DEBUG=1 .build/release/ZMeter                  # stdout 打印每次刷新汇总
ZMETER_WINDOW=1 ZMETER_DEBUG=1 .build/release/ZMeter  # 仪表盘显示为普通窗口（截图用）
ZMETER_EXPORT_TEST=1 swift run                        # 仅 Debug 构建（或 .build/debug/ZMeter）：首个快照就绪后把最新月/年 PNG + 全部 CSV 写到当前用户私密临时目录（stdout 打印路径）
ZMETER_AGENT=1                                        # 仪表盘默认打开 Agent 维度
ZMETER_SUBS=1                                         # 仪表盘默认展开订阅费用编辑模式
```

## URL Scheme 自动化

ZMeter 注册了 `zmeter://` URL Scheme，可用于 Shell / `cron`、Raycast、Alfred、Apple Shortcuts 与小组件联动：

| URL | 行为 |
| --- | --- |
| `zmeter://open` / `zmeter://dashboard` | 激活 ZMeter 并打开主仪表盘 |
| `zmeter://refresh` / `zmeter://reload` | 触发刷新（受 15 秒刷新冷却保护）并激活应用打开仪表盘；冷却期内仍会激活并展示缓存数据（`?silent=0` / `?background=false` 同样表示交互式刷新） |
| `zmeter://refresh?silent=1` / `zmeter://refresh?background=true` | 后台静默刷新，不激活应用也不弹出面板 |
| `zmeter://settings` / `zmeter://preferences` | 激活 ZMeter 并打开独立设置窗口 |
| `zmeter://settings/<tab>` / `zmeter://settings?tab=<tab>` | 打开设置窗口并跳转到指定标签页（支持 `general`、`menubar` / `menu-bar`、`providers`、`alerts` / `cli`） |
| `zmeter://subscriptions` / `zmeter://ledger` | 激活 ZMeter 并打开当前年份的订阅账本窗口 |
| `zmeter://subscriptions/2026` / `zmeter://subscriptions?year=2026` | 打开指定年份（`2000–2100`，query 无效值自动回退当前年份）的订阅账本 |

> 在 Shell 或 `cron` 中触发静默刷新时，建议搭配 macOS 的 `open -g`（background）参数，避免 Launch Services 在应用处理 URL 前把 ZMeter 切到前台。
>
> **诊断排错**：遇到未知路由、多余路径段或无效的设置标签页时，ZMeter 会拒绝路由且不激活应用，并向 `~/Library/Logs/ZMeter/zmeter.log`（及系统 Console 日志，category: `deeplink`）写入脱敏后的告警记录（query 参数值与敏感凭据均自动脱敏）。可通过菜单栏右键「打开日志」或在终端执行 `tail -n 20 ~/Library/Logs/ZMeter/zmeter.log` 查看失败原因。

### 常见集成示例

**Shell / `cron`**

```bash
# 后台静默刷新（不抢焦点、不弹面板）
open -g "zmeter://refresh?silent=1"

# 打开仪表盘 / 设置 / 指定年份订阅账本
open "zmeter://open"
open "zmeter://settings"
open "zmeter://subscriptions?year=2026"
```

```cron
# 每 10 分钟静默刷新一次
*/10 * * * * /usr/bin/open -g "zmeter://refresh?silent=1"
```

**Raycast（Quicklink 或 Script Command）**

- 新建 Quicklink，将 Link 设为 `zmeter://open`、`zmeter://settings` 或 `zmeter://subscriptions`。
- 静默刷新可新建 Script Command（`mode: silent`），执行 `open -g "zmeter://refresh?silent=1"`。

**Alfred（Workflow）**

- Keyword 节点连接 **Open URL**（`zmeter://open` / `zmeter://settings` / `zmeter://subscriptions?year={query}`），或连接 **Run Script** 执行 `open -g "zmeter://refresh?silent=1"`。

**Apple Shortcuts（快捷指令）**

- 添加 **Open URLs**（打开 URL）动作，填入 `zmeter://open`、`zmeter://settings` 或 `zmeter://subscriptions`。
- 如需无打扰后台刷新，可使用 **Run Shell Script**（运行 Shell 脚本）动作执行 `/usr/bin/open -g "zmeter://refresh?silent=1"`。

## 本地 HTTP API 与 MCP

在「设置 → 通用 → LOCAL API & MCP」中可按需启用仅绑定 `127.0.0.1` 的只读本地 HTTP API 与 Streamable HTTP MCP 服务（默认端口 `19849`，端口发现文件位于 `~/.config/zmeter/api-port`）：

| 端点 | 说明 |
| --- | --- |
| `GET /v1/health` | 返回服务状态、版本号、配额数据源健康度与上游服务状态 |
| `GET /v1/quota[?provider=<key>]` | 返回当前配额窗口、余量百分比与重置时间 |
| `GET /v1/usage` | 返回今日 / 本周 / 本月 / 全量用量汇总与实时活跃 Agent |
| `GET /v1/history[?provider=<key>]` | 返回本地配额燃尽历史采样 |
| `GET /v1/sessions[?date=...&limit=...&include_turns=true]` | 返回零 PII 会话摘要列表（默认 `limit=200`，上限 `1000`）。**注意**：为避免大响应阻塞轮询，默认省略逐轮 `turns` 明细（返回空数组 `[]`，同时保留 `turnCount` 及全部汇总字段）；如需逐轮 token 明细，请显式传入 `include_turns=true` |
| `POST /mcp` | 无状态 Streamable HTTP MCP（JSON-RPC 2.0），提供 `quota_status`、`usage_summary`、`quota_history`、`provider_health` 四个只读工具 |

## 已知事项

- 菜单栏空间不足时状态项会被折叠进 `«` 溢出区或隐藏在刘海后方（macOS 行为）；可 ⌘-拖拽调整图标位置让它常驻——ZMeter 为状态项设置了固定的 `autosaveName`，重启后会保留 ⌘-拖拽后的位置，并兼容 Ice 等菜单栏管理工具。若图标被隐藏无法点击，从 Finder、Spotlight 或启动台再次打开 ZMeter 即可直接唤出设置窗口。

## 自定义

- 刷新间隔：在设置面板的「刷新频率」中选择自动（AC 60s / 电池 180s / 空闲 3× 退避）、固定间隔（1 / 5 / 15 / 30 分钟）或手动刷新
- Agent 显示名/配色：`Sources/ZMeter/Charts.swift` 里的 `AgentStyle`
- 紧凑格式化：`Sources/ZMeter/Formatters.swift`
