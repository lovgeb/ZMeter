import Foundation

/// Additional Chinese translations for typed diagnostics, inline recovery banners,
/// local runtime failure states, and direct API balance labels/errors.
let diagnosticsZhMap: [String: String] = [
    // Direct API balance metric labels
    "Balance": "余额",
    "Paid": "充值",
    "Granted": "赠送",
    "Used": "已用",
    "Monthly": "月度",
    "Daily": "每日",
    "Top-up": "加购额度",
    "Messages": "消息额度",
    "Flow Actions": "流程额度",
    "Bonus": "赠送额度",
    "Add-on": "加量包",
    "Overage": "超额",
    "Local IDE": "本地 IDE",
    "IDE": "IDE",
    "Test Read": "测试读取",
    "Reading…": "读取中…",
    "Reads quotas automatically from local IDE files without an API key":
        "自动从本地 IDE 文件读取配额，无需 API 密钥",
    "Reading quotas automatically from local Windsurf app data. No API key required.":
        "自动从本地 Windsurf 应用数据读取配额，无需 API 密钥。",
    "Reading quotas automatically from local JetBrains IDE data. No API key required.":
        "自动从本地 JetBrains IDE 数据读取配额，无需 API 密钥。",
    "Local Windsurf quota state is encrypted and cannot be read without Keychain access.":
        "本地 Windsurf 配额数据已加密，无法在不访问钥匙串的情况下读取。",
    "No local quota file detected yet. Open the IDE and sign in to populate local state.":
        "尚未检测到本地配额文件。请打开 IDE 并登录以生成本地状态。",
    "Last read: %@": "上次读取：%@",
    "Just now": "刚刚",
    "Local quota updated": "本地配额已更新",
    "Enter Warp API key (wk-...)": "输入 Warp API 密钥（wk-...）",
    "Optional Keychain override token": "可选钥匙串覆盖令牌",
    "Auto-detected from local kiro-cli token database": "已从本地 kiro-cli 令牌数据库自动检测",

    // Direct API error guidance
    "Invalid API endpoint URL": "API 端点地址无效",
    "API key rejected (HTTP %d) — check your key in Settings":
        "API 密钥无效或已过期（HTTP %d）— 请在设置中检查密钥",
    "API key rejected — check your key in Settings": "API 密钥无效或已过期 — 请在设置中检查密钥",
    "Rate limited by provider — try again shortly": "服务商触发限流 — 请稍后重试",
    "Provider service error (HTTP %d) — try again later": "服务商接口异常（HTTP %d）— 请稍后重试",
    "Provider returned HTTP %d": "服务商返回 HTTP %d 错误",
    "Request timed out — check network and retry": "请求超时 — 请检查网络后重试",
    "Blocked unexpected redirect from provider": "已拦截来自服务商的异常重定向",
    "Provider response exceeded safety size limit": "服务商返回数据超出安全大小限制",
    "Unexpected response format from provider": "服务商返回的数据格式无法解析",
    "Network connection failed — check your connection": "网络连接失败 — 请检查网络后重试",
    "Provider API request failed — try again shortly": "服务商 API 请求失败 — 请稍后重试",

    // Local runtime typed diagnostics & recovery
    "Timed out": "连接超时",
    "Timed out on port %d": "端口 %d 连接超时",
    "HTTP %d": "HTTP %d",
    "Invalid response": "响应无效",
    "Retry local runtimes": "重试本地运行时",
    "Open Local Runtimes settings": "打开本地运行时设置",

    // Custom pricing diagnostics & recovery
    "Reveal in Finder": "在访达中显示",
    "Could not create custom-pricing.json: %@": "无法创建 custom-pricing.json：%@",
    "Could not open custom-pricing.json with the default editor.": "无法使用默认编辑器打开 custom-pricing.json。",
    "Could not parse custom-pricing.json: %@": "无法解析 custom-pricing.json：%@",
    "Invalid JSON syntax — fell back to built-in rates.": "JSON 语法无效，已回退内置费率。",
    "Invalid JSON": "JSON 格式无效",
    "Root must be a JSON object": "根节点必须是 JSON 对象",
    "Path outside allowed directory": "文件路径超出允许目录",
    "Unreadable or disallowed file": "文件不可读或不被允许",

    // Live models.dev pricing catalog sync
    "Live pricing catalog": "实时定价目录",
    "Auto-sync pricing catalog": "自动同步定价目录",
    "Refreshes daily with conditional checks and offline cache": "每日条件检查更新并保留离线缓存",
    "Sync now": "立即同步",
    "Synced": "已同步",
    "Syncing": "同步中",
    "Cached": "已缓存",
    "Fetch latest model rates from models.dev": "从 models.dev 获取最新模型费率",
    "Pricing catalog sync failed": "定价目录同步失败",
    "Couldn't reach models.dev.": "无法连接 models.dev。",
    "Pricing catalog request timed out.": "定价目录请求超时。",
    "models.dev returned HTTP %d.": "models.dev 返回 HTTP %d。",
    "Blocked unexpected redirect from models.dev.": "已拦截来自 models.dev 的异常重定向。",
    "Pricing catalog response exceeded the 2 MiB limit.": "定价目录响应超出 2 MiB 限制。",
    "Received an invalid pricing catalog response.": "收到的定价目录数据无效。",
    "Using cached catalog.": "当前仍使用本地缓存目录。",
    "Using bundled fallback rates.": "当前仍使用内置备用费率。",

    // Terminal launch & Automation permission recovery
    "Automation permission denied. Command copied to clipboard.": "自动化权限被拒绝，命令已复制到剪贴板。",
    "Could not open Terminal. Command copied to clipboard.": "无法打开终端，命令已复制到剪贴板。",
    "Open Automation Settings": "打开自动化设置",

    // Provider status polling inline feedback
    "Checking": "检查中",
    "Checking provider statuses…": "正在检查服务商状态…",
    "Check failed": "检查失败",
    "Checked %@": "%@检查",
    "1 check failed": "1 项检查失败",
    "%d checks failed": "%d 项检查失败",
    "Last checked: %@": "上次检查：%@",
    "%d failed": "%d 项失败",

    // Session Explorer Optimize diagnostics
    "Optimize": "优化诊断",
    "All Time": "全部时间",
    "total": "总计",
    "Transcript Waste": "对话冗余",
    "Config Audits": "配置审计",
    "HIGH": "高",
    "MEDIUM": "中",
    "LOW": "低",
    "Read-only local scan": "本地只读扫描",
    "Rescan": "重新扫描",
    "Scanning…": "扫描中…",
    "Setup Health Grade": "配置健康评级",
    "1 diagnostic detected": "检测到 1 项诊断",
    "%d diagnostics detected": "检测到 %d 项诊断",
    "No diagnostics detected": "未检测到浪费项",
    "Estimated Reclaimable Spend": "预计可节省费用",
    "%@ reclaimable tokens": "预计可回收 %@ tokens",
    "Breakdown": "分类概览",
    "1 finding": "1 项",
    "%d findings": "%d 项",
    "Scanned local sources: %@": "已扫描本地来源：%@",
    "Partial config coverage (%d skipped)": "部分配置覆盖（已跳过 %d 项）",
    "Actionable Diagnostics": "可执行优化建议",
    "1 prioritized finding": "1 项优先建议",
    "%d prioritized findings": "%d 项优先建议",
    "View Affected Sessions": "查看相关会话",
    "Copy Fix Guidance": "复制修复指南",
    "Copied": "已复制",
    "Manual fix:": "手动修复：",
    "est. %@ wasted": "预计浪费 %@",
    "est. %@": "预计 %@",
    "Scanning local transcripts and agent configs…": "正在扫描本地会话日志与 Agent 配置…",
    "No token waste detected": "未检测到明显 Token 浪费",
    "Your local transcripts and agent configs look efficient for this time window.":
        "当前时间范围内的本地会话日志与 Agent 配置表现良好。",
    "Clear diagnostic session filter": "清除诊断会话筛选",
    "local configs": "本地配置",
    "1 session": "1 个会话",
    "%d sessions": "%d 个会话",
    "1 idle server": "1 个闲置服务",
    "%d idle servers": "%d 个闲置服务",
    "%@ loaded every turn": "每轮加载 %@",
    "%d local entries": "%d 个本地条目",
    "unreadable or symlinked": "不可读或为符号链接",
    "unreadable or oversized": "不可读或超出大小限制",
    "malformed JSON": "JSON 格式无效",
    "Repeated File Re-reads": "重复读取同一文件",
    "Same files read 4+ times across %d runs (%d redundant reads), inflating context.":
        "在 %d 个会话中同一文件被重复读取 4 次以上（共 %d 次冗余读取），持续膨胀上下文。",
    "Pin key files or summarize interfaces in CLAUDE.md instead of re-reading each turn.":
        "在 CLAUDE.md 中固定关键文件或总结接口结构，避免每轮重复读取。",
    "Use targeted line-range reads (offset + limit) instead of repeated full-file reads.":
        "使用按行范围读取（offset + limit），避免反复读取整份文件。",
    "Junk Directory Reads": "误读构建与依赖目录",
    "Detected %d reads inside generated directories (%@) across %d sessions.":
        "在 %d 次读取中访问了生成物目录（%@），涉及 %d 个会话。",
    "Add generated folders (node_modules, .git, dist, build, .build) to .claudeignore.":
        "将生成目录（node_modules、.git、dist、build、.build）加入 .claudeignore。",
    "Instruct agents in CLAUDE.md to skip dependency and build output directories.":
        "在 CLAUDE.md 中明确要求 Agent 跳过依赖和构建产物目录。",
    "Turn Retry Loops": "工具调用重试循环",
    "Detected %d repeated tool retries or error turns across %d sessions.":
        "检测到 %d 次连续重复工具调用或报错重试，涉及 %d 个会话。",
    "Interrupt and redirect sessions when the same failing tool call repeats 3+ times.":
        "当同一失败工具调用连续重试 3 次以上时，及时中断并纠正方向。",
    "Provide failing test output or exact reproduction commands up front.":
        "提前提供失败测试输出或精确复现命令。",
    "Low Read-to-Edit Ratio": "读写比例失衡",
    "%d sessions ran 12+ reads or searches with minimal edits (10:1+ ratio).":
        "%d 个会话执行了 12 次以上读取或搜索，但代码修改极少（读写比 ≥ 10:1）。",
    "Name target files or symbols in your initial prompt to reduce exploratory reads.":
        "在初始提示中直接指出目标文件或符号，减少探索性读取。",
    "Use a lighter model or /compact between codebase exploration and implementation.":
        "在代码探索与实现之间使用轻量模型或执行 /compact 压缩上下文。",
    "Context-Heavy Sessions": "高上下文会话",
    "%d long sessions exceeded 120K average context tokens per turn.":
        "%d 个长会话每轮平均上下文超过 120K tokens。",
    "Start a fresh session or run /compact after each subtask to trim stale history.":
        "每个子任务后开启新会话或运行 /compact，清理陈旧历史。",
    "Keep terminal outputs and log dumps concise so large results do not linger.":
        "保持终端输出和日志精简，避免大段结果滞留上下文。",
    "Cost Outliers": "高费用异常会话",
    "%d sessions cost at least 3x your median session spend.":
        "%d 个会话的费用达到中位会话费用的 3 倍及以上。",
    "Inspect top outlier sessions in Sessions mode for runaway loops or huge context.":
        "在会话模式中查看高费用异常会话，排查失控循环或过大上下文。",
    "Switch routine refactoring or exploration steps to a lower-cost model tier.":
        "将常规重构或代码探索步骤切换到更低成本的模型档位。",
    "Unused MCP Servers": "未使用的 MCP 服务",
    "Found %d unused MCP servers in %@ adding tool schema overhead every turn.":
        "发现 %d 个位于 %@ 的闲置 MCP 服务，每轮都会产生工具 Schema 开销。",
    "Review mcpServers in %@ and remove servers you no longer use.":
        "检查 %@ 中的 mcpServers 并移除不再使用的服务。",
    "Use project-scoped MCP configs instead of loading global servers in every session.":
        "优先使用项目级 MCP 配置，避免每轮全局加载闲置服务。",
    "Uncapped BASH_MAX_OUTPUT_LENGTH": "未限制 BASH_MAX_OUTPUT_LENGTH",
    "BASH_MAX_OUTPUT_LENGTH in settings.json is %d chars, allowing verbose output bloat.":
        "settings.json 中的 BASH_MAX_OUTPUT_LENGTH 为 %d 字符，过长输出会膨胀上下文。",
    "BASH_MAX_OUTPUT_LENGTH is unset in settings.json, allowing large outputs to bloat context.":
        "settings.json 未配置 BASH_MAX_OUTPUT_LENGTH，大段输出可能膨胀上下文。",
    "Open ~/.claude/settings.json and set env.BASH_MAX_OUTPUT_LENGTH to \"30000\" (or lower).":
        "打开 ~/.claude/settings.json，将 env.BASH_MAX_OUTPUT_LENGTH 设为 \"30000\"（或更低）。",
    "Pipe verbose test or build commands through tail or focused grep filters.":
        "对冗长的测试或构建命令使用 tail 或精简的 grep 过滤输出。",
    "Oversized CLAUDE.md": "CLAUDE.md 体积过大",
    "CLAUDE.md is %@ and injected every turn, adding recurring prompt token overhead.":
        "CLAUDE.md 体积达 %@ 且每轮注入上下文，带来持续提示词开销。",
    "Trim CLAUDE.md below 8 KB by moving reference docs into on-demand files.":
        "将 CLAUDE.md 精简至 8 KB 以内，把参考文档拆分到按需文件。",
    "Keep only high-signal build commands, guardrails, and architecture pointers.":
        "仅保留高价值的构建命令、护栏约束与架构索引。",
    "Unused Skills, Agents, or Commands": "未使用的 Skills、Agents 或 Commands",
    "Found %d local extension entries across %@ whose metadata adds recurring prompt overhead.":
        "发现 %d 个本地扩展条目（位于 %@），其元数据会带来持续的提示词开销。",
    "Archive or remove unused entries under ~/.claude/skills/, agents/, and commands/.":
        "归档或移除 ~/.claude/skills/、agents/ 和 commands/ 下不再使用的条目。",
    "Keep only actively used workflows installed so prompt metadata stays compact.":
        "仅保留常用工作流，保持提示词元数据精简。"
]
