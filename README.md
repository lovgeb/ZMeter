# ZMeter

macOS 菜单栏应用，实时跟踪**所有 AI 编程 Agent** 的 token 消耗（ZCode/GLM、Claude Code、Codex、OpenCode、Hermes、Oh My Pi、Cline、DevEco 等，凡 tokscale 支持的都会自动发现）。

数据层是 [tokscale](https://github.com/junhoyeo/tokscale) CLI——它自动扫描各 Agent 写在本地的会话数据（如 `~/.zcode/cli/db/db.sqlite`、`~/.claude/projects/`、`~/.hermes/state.db`）。ZMeter 只是一层薄薄的 AppKit + SwiftUI 壳：定时调 `tokscale graph` 拿 JSON 并渲染，不做自己的解析，跟随上游。

## 界面

- **菜单栏**：左侧**双环**（电池同款黑白灰：标签色弧线 = 余量、灰轨道 = 总量；外环 = Z.ai 5 小时 Session、内环 = Weekly）+ 右侧今日 token 总量数字；状态项宽度自适应内容（fittingSize，含 4pt 内边距、5pt 环数间距），与系统图标间距一致
  - 悬停提示含完整细节：各 Agent 今日消耗、Session/Weekly 配额与重置时间
  - 左键：弹出仪表盘
  - 右键：菜单（Refresh / Launch at Login / Open TUI / Quit）
  - 调试窗口顶部会渲染一条状态项预览条（所见即菜单栏效果），方便调样式
- **仪表盘**（SwiftUI popover，**界面语言跟随系统**：中文系统全中文界面，其他语言英文；见 `Localization.swift` 的 L() 表）：
  - Hero 卡（面板首卡）：**两行 stat**（今日 token 24pt 锚点 + 右侧 est. cost；in · out · cache），右上角消息数；底部小字**配额行**：`5h 93% · resets 10:37   weekly 32% · resets 10/2 09:54`；长数字靠 minimumScaleFactor 兜底，永不截断
  - **Antigravity IDE 采集**：tokscale 的 antigravity 集成需要在 IDE 语言服务器运行时执行 `tokscale antigravity sync` 才能采到数据；ZMeter 已把 sync 自动化进刷新循环（5 分钟节流、与 graph 同队列排序，IDE 关闭时开销极小），IDE 开着使用即被持续采集，数据经 tokscale 的 `antigravity` client 自动进入面板
  - **Antigravity 路由拆分**（OmpReader.swift）：omp（Oh My Pi）会把部分请求走 Antigravity（provider=google-antigravity），tokscale 把这些量并进同名模型；ZMeter 自行解析 `~/.omp/agent/sessions/**.jsonl`，把这部分拆成独立的 `antigravity/<模型>` 条目（如 antigravity/gemini-3.8-flash），并从原模型条目按比例扣减，这些条目与其他模型一样统一排列在费用榜中（费用 $0 排在后部，展开更多可见）；拆分行带**完整 in/out/cacheRead/cacheWrite 分项**（费用条五段与悬停明细照常工作；omp 的 reasoningTokens 是 output 子集、tokscale 口径不计数，故不单列）；仅解析近 32 天内有修改的会话文件
  - **AutoClaw 支持**：AutoClaw 用智谱套餐但有自己的 trace 格式（tokscale 不识别），ZMeter 直接解析 `~/Library/Application Support/AutoClaw*/accounts/*/runtime/traces/**/*.jsonl` 的 `model.response` 用量行，作为独立 client `autoclaw` 合入今日/周/月、Agent 图例与堆叠图（龙虾图标取自本机 AutoClaw.app）；文件按 mtime 缓存，老文件不重复解析
  - **DevEco 支持**（DevecoReader.swift）：华为鸿蒙开发智能体（DevEco Studio 搭载 / `deveco` CLI，OpenCode 系格式） tokscale 不识别，ZMeter 直接读 `~/.local/share/deveco/deveco.db`（SQLite）的 `message` 表：每行 `data` JSON 里的 tokens/modelID/cost 用**多路径 json_extract** 一次解析。刷新是增量的——先按 session 用索引列 `MAX(time_updated)` 做水印（不触碰大 JSON blob），只重算有变化的会话，空闲时开销接近零。用量以独立 client `deveco` 注入 tokscale 的 contributions（client `deveco` × 归一化小写模型名 glm-5.3-flash / glm-5.3），因此今日/周/月、Agent 图例、30 天 Agent 堆叠、模型费用榜与"使用方"提示全部自动生效；订阅内费用 $0 排行靠后；15 分钟内有活动计为 working now；图标取自本机 DevEco Studio（三角标 PNG 已随包内置），主题色为 HarmonyOS 蓝
  - **近 30 天堆叠卡**（参考 Syrtis 的 token 用量卡）：**Model / Agent 分段切换**（切换堆叠维度与图例）、全量统计条（total tokens · active days / total cost / max day）、**30 天堆叠柱状图**（悬停看当日明细）、顶部横向图例：
    - Model 维度：按模型配色圆点（Top 8 + `+N`，点击可展开全部（最多 20），展开后按钮变「收起」）
    - Agent 维度：**主题色圆点横向列表**（颜色按用户指定映射：AutoClaw 灰、ZCode 黑、Hermes 白、CodeBuddy 蓝、Cline 黄、其余各固定主题色；浅色圆点/柱段带细描边；与堆叠柱颜色一一对应，悬停看明细）；两维度统一 9pt 字号、**两列网格**（完整显示名称与今日用量，3 列会截断；“+N”同样可展开）
  - **模型费用排行卡**（参考 Syrtis 的模型费用排行）：30 天窗口按费用排序，每行模型名 + token 总量、五段语义色条（in 蓝 / out 绿 / cache 橙 / cacheW 紫 / reason 粉）、绿色费用；悬停看分项数值百分比与使用方 Agent；默认 Top 8，可展开更多
  - **计费净化**（SnapshotBuilder.saneCostPerMillion = $10/M）：隐含单价超过 $10/M 的 provider 上报费用行（Hermes 代理曾上报 ~10⁶ 倍虚高价）从所有费用聚合中剔除（token 保留），排行卡显示橙色排除警告；28 天真实费用约 $2K 而非 $89.5M
  - 图标系统**照搬 Syrtis 的 AgentIconView 做法**：`Resources/icons/` 按客户端 ID 收录官方 SVG（矢量，缩小清晰）/PNG（claude.svg、opencode.svg、hermes.png、cline.png、micode.png 等 31 个，取自 Syrtis 仓库的 agent-icons + 各官方仓库）；渲染分两类——**mono 字形**（claude/gemini/opencode/copilot/qwen）以模板渲染染白放在品牌色圆盘上，**full 图标**（codex/kimi/hermes/cline/omp 等）原样呈现（cline/hermes 加白色底衬、cline 0.82 缩进）；无资产的客户端回退到本机 app 图标（ZCode.app、CodeBuddy CN.app）或品牌色首字母盘。品牌色表移植自 Syrtis 的 ClientRegistry
  - **形状与尺寸统一**：所有来源（SVG 矢量 / PNG / 本机 app 图标 / 首字母）一律渲染为同尺寸圆形容器；加载时对位图做 **alpha 包围盒裁剪**（ rasterize 到 256px 方画布后裁掉透明边距），使每个品牌图形等比撑满圆盘（占比 0.9），非方形 SVG 画幅已垫方（omp、amp）；底衬：cline/hermes 白、mux/amp 黑、omp 深灰；app 图标画布自带透明边距，放大约 1.35 倍使其图形本体撑满圆（ZCode、CodeBuddy）
  - 底部：Week / Month 汇总
  - 工具行：**Quit**（左端，电源图标）、TUI 按钮（打开 tokscale 交互界面）、Launch at Login 开关（右端）
  - 调试钩子：`ZMETER_AGENT=1` 默认打开 Agent 维度
  - **月度导出**（MonthlyReport.swift，头部分享图标）：每个自然月一张 **PNG 报表卡**（月度汇总 stat、按 Agent 每日堆叠图 + 图例、Agent 明细表（token / 调用次数 / 活跃天数 / 费用）、模型排行（Top 12 + 其余合计、份额条）、参考价脚注；ImageRenderer 固定浅色 2x 渲染，与系统主题无关），或一份覆盖**全部月份**的 CSV（UTF-8 BOM + CRLF，Excel 直接打开：月度汇总 / 月份×Agent / 月份×Agent×模型 三个分区，原始计数、费用 4 位小数）。按月聚合复用 SnapshotBuilder 同一次遍历与费用净化（suspect 行剔除口径一致），AutoClaw/DevEco/omp 全部合入，月份列 `2026-10` 可直接排序透视。tokscale 无单次请求时长，"用时"以**调用次数 + 活跃天数**承载；调用次数仅有按 Agent 数据的来源（AutoClaw、DevEco），tokscale 客户端为 "—"（日总量只在月度汇总体现）。AutoClaw 订阅内用量费用按 $0 计（与面板一致）
- 每 60 秒自动刷新；打开面板时数据超过 15 秒旧则先刷
- **节能调度**（`Store.startScheduler`）：刷新节奏自适应——AC 供电 60s / 电池 180s；面板空闲（连续 10 分钟无 Agent 活动）再退避 3×；定时器带 25% tolerance 供系统合并唤醒；"working now" 的 hourly 查询最多每 2 分钟一次；配额网络请求独立缓存 5 分钟。电池闲置时 node 子进程拉起频率从每分钟 2 次降到约每 9 分钟 2 次
- 面板**可滚动**：固定最大高度（约 650pt），顶部刷新栏与底部工具栏始终钉住，中间内容（四张卡 + Agent 列表）超限时滚动

## 配额数据来源

菜单栏的 `95%` 是智谱 GLM Coding Plan 的 5 小时 Session 配额余量，来自 `tokscale usage`（网络请求）。API key 优先取环境变量 `GLM_API_KEY`，否则自动读 zcode 自己的 `~/.zcode/cli/config.json`（`model.main.apiKey`），零配置可用。配额独立缓存 5 分钟，避免频繁请求；取不到时标题只显示 token 数。

## 依赖

```bash
npm install -g tokscale
```

GUI 应用拿不到 shell 的 PATH，ZMeter 首次启动会通过 `zsh -l -c "command -v tokscale"` 定位二进制并缓存到 `UserDefaults`（域名跟随 bundle identifier）。全局二进制缺失时回退 `npx -y tokscale@latest`。

## 构建与运行

```bash
make bundle   # swift build -c release + 打包成 .build/ZMeter.app（ad-hoc 签名）
make run      # 打包并启动
```

要求 macOS 13+。

### 调试

```bash
ZMETER_DEBUG=1 .build/release/ZMeter      # stdout 打印每次刷新汇总
ZMETER_WINDOW=1 ZMETER_DEBUG=1 .build/release/ZMeter   # 仪表盘显示为普通窗口（截图调试用）
ZMETER_EXPORT_TEST=1                      # 首个快照就绪后把最新月 PNG + 全部月 CSV 写到 /tmp/zmeter-export-test（免弹窗）
```

## 已知事项

- **菜单栏空间不足时状态项会被折叠进 `«` 溢出区**（macOS 行为，菜单栏塞满 iStat 之类就会发生）。点 `«` 可见；想常驻可 ⌘-拖拽调整其他图标或用菜单栏管理工具把它固定。
- 费用是 tokscale 按内置定价的估算；个别路由/免费模型的历史定价很离谱（All time 可能显示天文数字），今日数据通常是合理的。
- tokscale 支持通过 `GLM_API_KEY` / `ZAI_API_KEY` 查询智谱订阅配额（`tokscale usage`），如需"剩余配额"显示可在此基础上扩展。

## 改动点

- 刷新间隔：`Sources/ZMeter/AppDelegate.swift` 里的 `refreshInterval`（Timer）
- Agent 显示名/配色：`Sources/ZMeter/Sparkline.swift` 里的 `AgentStyle`
- 紧凑格式化：`Sources/ZMeter/Formatters.swift`
