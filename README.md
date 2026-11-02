<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="ZMeter — macOS 菜单栏应用，实时跟踪所有 AI 编程 Agent 的 token 消耗与订阅配额">
</p>

<p align="center">
  <img src="./assets/readme/dashboard.png" width="400" alt="ZMeter 仪表盘：正在工作的 Agent、今日 token 汇总与配额、近 30 天堆叠图、模型用量排行">
</p>

## 这是什么

ZMeter 是一枚 macOS 菜单栏图标：**外环 5 小时 Session 配额、内环 Weekly 配额**，旁边是今日 token 总量；点开是一块 SwiftUI 仪表盘，把**所有 AI 编程 Agent** 的消耗放进同一个视图。

数据层是 [tokscale](https://github.com/junhoyeo/tokscale)——它自动扫描各 Agent 写在本地的会话数据（如 `~/.zcode/cli/db/db.sqlite`、`~/.claude/projects/`、`~/.hermes/state.db`）。ZMeter 是薄薄一层 AppKit + SwiftUI 壳：定时调 `tokscale graph` 拿 JSON 渲染，自己不做解析、跟随上游；但 tokscale 不识别的三个格式由 ZMeter 自建增量 reader 直接补齐（见[数据源](#数据源)）。

订阅配额依托 tokscale 的多 provider 订阅查询——上游已支持智谱 GLM、Claude、Codex、Copilot、Kimi、MiniMax 等 9 家，ZMeter 当前接入智谱 GLM Coding Plan（详见[订阅配额](#订阅配额)）。

<p align="center">
  <img src="./assets/readme/dataflow.svg" width="100%" alt="数据流：各 Agent 本地会话数据与 ZMeter 自建 Reader 汇入仪表盘">
</p>

## 功能

**菜单栏**

- 双环（电池同款黑白灰）：外环 Z.ai 5h Session、内环 Weekly 配额余量；右侧今日 token 数字，宽度自适应内容
- 悬停提示含完整细节：各 Agent 今日消耗、Session/Weekly 配额与重置时间
- 左键弹出仪表盘，右键菜单：Refresh / Launch at Login / Open TUI / Quit

**仪表盘**（SwiftUI popover，界面语言跟随系统）

- **正在工作**：15 分钟内有活动的 Agent 及当前模型；AutoClaw 以 lastActivity/lastWrite 双信号判定，长工具调用期不漏判
- **今日 hero 卡**：in · out · cache 分项、估算费用、配额行（`5h 76% · resets 00:49   weekly 54% · resets 11/4`）
- **近 30 天堆叠卡**：Model / Agent 两维度切换（图例与堆叠柱联动），Top 8 + `+N` 可展开，悬停看当日明细
- **模型排行**：30 天窗口按用量/费用排序，五段语义色条（in 蓝 / out 绿 / cache 橙 / cacheW 紫 / reason 粉），悬停看分项与使用方 Agent
- Week / Month 汇总行；面板超限时中部可滚动，刷新栏与工具栏钉住

**月报导出**

- 每个自然月一张 PNG 报表卡：月度汇总、按 Agent 每日堆叠图、Agent 明细表、模型排行与参考价脚注（固定浅色 2x 渲染）
- 或一份覆盖全部月份的 CSV（UTF-8 BOM + CRLF，Excel 直接打开）：月度汇总 / 月份×Agent / 月份×Agent×模型 三个分区

**其他**

- **计费净化**：隐含单价超过 $10/M 的异常上报费用行从所有费用聚合中剔除（token 保留），排行卡显示排除警告
- **节能调度**：AC 供电 60s / 电池 180s，面板空闲再退避 3×，定时器带 25% tolerance；打开面板时数据超过 15 秒旧则先刷
- 31 个客户端官方图标（SVG 矢量优先），统一渲染为圆形容器；无资产的回退本机 app 图标或品牌色首字母盘

## 数据源

| 来源 | 采集方式 |
| --- | --- |
| tokscale 支持的客户端 | 自动发现（ZCode/GLM、Claude Code、Codex、OpenCode、Hermes、Oh My Pi、Cline、Kimi 等） |
| AutoClaw | 直接解析 `~/Library/Application Support/AutoClaw*/accounts/*/runtime/traces/**/*.jsonl` 的用量行，按 mtime 缓存 |
| DevEco（鸿蒙开发智能体） | 直读 `~/.local/share/deveco/deveco.db`：先按 session 水印增量，只重算有变化的会话，空闲开销接近零 |
| omp → Antigravity 路由 | 解析 `~/.omp/agent/sessions/**.jsonl`，拆出独立 `antigravity/<模型>` 条目并按比例扣减原模型 |
| Antigravity IDE | 自动化 `tokscale antigravity sync`（5 分钟节流），IDE 开着即被持续采集 |

AutoClaw / DevEco 的用量以独立 client 注入，今日/周/月、Agent 图例、30 天堆叠与模型费用榜全部自动生效。

## 订阅配额

菜单栏双环可视化的是**订阅套餐配额**：外环 Z.ai GLM Coding Plan 的 5 小时 Session 余量、内环 Weekly 余量，悬停可见重置时间。数据来自 `tokscale usage`（网络请求，独立缓存 5 分钟）；API key 优先取环境变量 `GLM_API_KEY`，否则自动读 zcode 的 `~/.zcode/cli/config.json`（`model.main.apiKey`），零配置可用。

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

依赖 [tokscale](https://github.com/junhoyeo/tokscale)：

```bash
npm install -g tokscale
```

GUI 应用拿不到 shell 的 PATH：ZMeter 首次启动通过 `zsh -l -c "command -v tokscale"` 定位二进制并缓存到 `UserDefaults`；全局二进制缺失时回退 `npx -y tokscale@latest`。

## 构建与运行

```bash
make bundle   # swift build -c release + 打包成 .build/ZMeter.app（ad-hoc 签名）
make run      # 打包并启动
```

要求 macOS 13+。

### 调试

```bash
ZMETER_DEBUG=1 .build/release/ZMeter                  # stdout 打印每次刷新汇总
ZMETER_WINDOW=1 ZMETER_DEBUG=1 .build/release/ZMeter  # 仪表盘显示为普通窗口（截图用）
ZMETER_EXPORT_TEST=1                                  # 首个快照就绪后把最新月 PNG + 全部月 CSV 写到 /tmp/zmeter-export-test
ZMETER_AGENT=1                                        # 仪表盘默认打开 Agent 维度
```

## 已知事项

- 菜单栏空间不足时状态项会被折叠进 `«` 溢出区（macOS 行为）；可 ⌘-拖拽调整其他图标位置让它常驻。
- 费用是 tokscale 按内置定价的估算；个别路由/免费模型的历史定价很离谱，All time 可能显示天文数字，今日数据通常是合理的。

## 自定义

- 刷新间隔：`Sources/ZMeter/AppDelegate.swift` 里的 `refreshInterval`
- Agent 显示名/配色：`Sources/ZMeter/Sparkline.swift` 里的 `AgentStyle`
- 紧凑格式化：`Sources/ZMeter/Formatters.swift`
