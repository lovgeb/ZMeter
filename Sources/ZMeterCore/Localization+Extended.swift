import Foundation

let zhMapExtended: [String: String] = [
    "Network proxy": "网络代理",
    "Optional HTTP, HTTPS, or SOCKS5 proxy; local addresses bypass automatically":
        "可选 HTTP、HTTPS 或 SOCKS5 代理；本地地址自动直连",
    "Proxy URL must start with http://, https://, or socks5://.":
        "代理地址必须以 http://、https:// 或 socks5:// 开头。",
    "Proxy URL must not include embedded credentials (user:pass@).":
        "代理地址不能包含内嵌凭据（user:pass@）。",
    "Proxy URL must include a host name or IP address.":
        "代理地址必须包含主机名或 IP 地址。",
    "Proxy URL must include a port between 1 and 65535.":
        "代理地址必须包含 1 到 65535 之间的端口。",
    "Enter a proxy URL in the format scheme://host:port.":
        "请按 scheme://host:port 格式输入代理地址。",
    "OpenRouter / Credits JSON": "OpenRouter / 余额 JSON",
    "OpenAI / Usage & Billing": "OpenAI / 用量与账单",
    "Anthropic / Admin Limits": "Anthropic / 管理限额",
    "LiteLLM / Key Info": "LiteLLM / 密钥信息",
    "Custom JSON Path": "自定义 JSON 路径",
    "JSON Path": "JSON 路径",
    "Endpoint saved — add an API key to poll": "端点已保存 — 请添加 API 密钥以开始轮询",
    "Endpoint saved — polling is paused until both a valid URL and at least one JSON value path are set.":
        "端点已保存 — 在填写有效 URL 且至少设置一个 JSON 数值路径前，轮询将保持暂停。",
    "Endpoint settings saved": "端点设置已保存",
    "Add an Endpoint URL and at least one JSON value path to enable polling and testing.":
        "请填写端点 URL 并至少添加一个 JSON 数值路径以启用轮询和测试。",
    "Add an Endpoint URL to enable polling and testing.": "请填写端点 URL 以启用轮询和测试。",
    "Enable Allow local HTTP and add at least one JSON value path to enable polling and testing.":
        "请开启“允许本地 HTTP”并至少添加一个 JSON 数值路径以启用轮询和测试。",
    "Enable Allow local HTTP to use localhost or 127.0.0.1.":
        "请开启“允许本地 HTTP”以使用 localhost 或 127.0.0.1。",
    "Enter a valid HTTPS Endpoint URL and at least one JSON value path to enable polling and testing.":
        "请输入有效的 HTTPS 端点 URL 并至少添加一个 JSON 数值路径以启用轮询和测试。",
    "Enter a valid HTTPS Endpoint URL to enable polling and testing.":
        "请输入有效的 HTTPS 端点 URL 以启用轮询和测试。",
    "Add at least one JSON value path to enable polling and testing.":
        "请至少添加一个 JSON 数值路径以启用轮询和测试。",
    "Add an API key to test this endpoint.": "请添加 API 密钥以测试此端点。",
    "Remove provider and saved key?": "移除服务商和已保存的密钥？",
    "Remove provider?": "移除此服务商？",
    "Verified: %@ %@ (%d%% left)": "已验证：%@ %@（剩余 %d%%）",
    "Verified: %@ %@": "已验证：%@ %@",
    "Quota Endpoint": "额度端点",
    "Preset": "预设",
    "Endpoint URL": "端点 URL",
    "Auth Header": "认证请求头",
    "Header Name": "请求头名称",
    "Header Prefix": "请求头前缀",
    "Bearer (optional)": "Bearer（可选）",
    "Currency Path": "货币路径",
    "Remaining Path": "剩余路径",
    "Limit Path": "限额路径",
    "Used Path (optional)": "已用路径（可选）",
    "Allow local HTTP (localhost / 127.0.0.1)": "允许本地 HTTP（localhost / 127.0.0.1）",
    "Invalid HTTPS endpoint URL": "无效的 HTTPS 端点 URL",
    "Disallowed HTTP redirect": "不允许的 HTTP 重定向",
    "Status colors": "状态颜色",
    "High contrast": "高对比度",
    "Uses 4.5:1 status colors; also enabled automatically with macOS Increase Contrast":
        "使用 4.5:1 高对比度状态色；开启 macOS 增强对比度时自动生效",
    "Healthy": "充裕",
    "Warning": "偏低",
    "Critical": "告急",
    "Menu Bar · Popover · Widgets": "菜单栏 · 弹窗 · 小组件",
    "Reset to defaults": "恢复默认",
    "Restore default order": "恢复默认顺序",
    "Provider order updated": "提供方顺序已更新",
    "Provider order restored": "已恢复默认顺序",
    "Switched from Auto: Limiting to Pinned": "已从“自动：最紧配额”切换为已固定",
    "Switched from Frontmost App to Pinned": "已从“当前应用”切换为已固定",
    "Visible rows": "可见配额行",
    "Visible rows for %@": "%@ 的可见配额行",
    "Restore defaults": "恢复默认",
    "All rows hidden": "所有配额行已隐藏",
    "Drag to reorder": "拖动以调整顺序",
    "Exchange rate refresh failed": "汇率刷新失败",
    "Couldn't reach the rate service.": "无法连接汇率服务。",
    "Exchange rate request timed out.": "汇率请求超时。",
    "Rate service returned HTTP %d.": "汇率服务返回 HTTP %d。",
    "Received an invalid rate response.": "收到的汇率数据无效。",
    "Using saved rates.": "当前仍使用已保存的汇率。",
    "Using offline fallback rates.": "当前仍使用离线备用汇率。",
    "Menu bar preview": "菜单栏预览",
    "Creates one menu bar item per provider. Global readouts appear once on the first item.":
        "为每个服务创建独立菜单栏图标。全局读数仅显示在首个图标上。",
    "Showing Merged — Auto-Limiting is active": "当前显示合并布局 — 已启用自动限额",
    "Showing Merged — Frontmost App is active": "当前显示合并布局 — 已启用当前应用模式",
    "Showing Merged — Stacked requires 2 providers": "当前显示合并布局 — 堆叠需要 2 个服务",
    "Showing Merged — Stacked is unavailable with Icon readout": "当前显示合并布局 — 仅图标模式不支持堆叠",
    "Showing Merged — Stacked requires a per-provider readout (%, Reset, or % · Reset)":
        "当前显示合并布局 — 堆叠需要按服务显示读数（%、重置或 % · 重置）",
    "Use uppercase letters, digits, and underscores (e.g. MY_API_KEY)":
        "请使用大写字母、数字和下划线（例如 MY_API_KEY）",
    "%@ is a reserved system variable and cannot be used":
        "%@ 为系统保留环境变量，不可使用",
    "%@ is already used by %@": "%@ 已被 %@ 使用",
    "%@ is already assigned to %@": "%@ 已分配给 %@",
    "e.g. %@": "例如 %@",
    "Live Quota": "实时配额",
    "Balance API": "余额 API",
    "Endpoint": "端点",
    "Custom Endpoint": "自定义端点",
    "Probe + Env": "探测 + 环境变量",
    "Tokscale Env": "Tokscale 环境变量",
    "Reference Only": "仅参考",
    "Supports live quota polling via web session, OAuth, or API key":
        "支持通过网页会话、OAuth 或 API 密钥轮询实时配额",
    "Supports live quota polling and tokscale environment injection":
        "支持实时配额轮询与 tokscale 环境变量注入",
    "Polls live credit balance directly via provider API":
        "直接通过提供方 API 轮询实时余额",
    "Polls custom JSON endpoint and injects %@ into tokscale":
        "轮询自定义 JSON 端点并将 %@ 注入 tokscale",
    "Polls live balance from your custom HTTPS JSON endpoint":
        "从自定义 HTTPS JSON 端点轮询实时余额",
    "Supports connection probing and injects %@ into tokscale":
        "支持连通性探测并将 %@ 注入 tokscale",
    "Injects %@ into tokscale subprocess runs":
        "在 tokscale 子进程运行时注入 %@",
    "Injects Keychain secret as %@ into tokscale runs":
        "将钥匙串密钥作为 %@ 注入 tokscale 运行环境",
    "Not wired to runtime. Configure a Runtime Env Var to inject this key into tokscale.":
        "未接入运行时。请配置运行时环境变量以将此密钥注入 tokscale。",
    "Runtime Env Var": "运行时环境变量",
    "Runtime Env Var (optional)": "运行时环境变量（可选）",
    "Valid": "有效",
    "Invalid": "无效",
    "Saved in Keychain and wired to %@.": "已保存至钥匙串并绑定到 %@。",
    "Saved in Keychain (not wired to runtime. Add an env var to inject into tokscale).":
        "已保存至钥匙串（未接入运行时。请添加环境变量以注入 tokscale）。",
    "Not wired to runtime. Add an env var above to inject a Keychain key into tokscale.":
        "未接入运行时。在上方添加环境变量即可将钥匙串密钥注入 tokscale。",
    "Runtime env var set to %@.": "运行时环境变量已设为 %@。",
    "Runtime env var cleared.": "已清除运行时环境变量。",
    "Expanded": "已展开",
    "Collapsed": "已收起",
    "Sorted ascending": "升序排列",
    "Sorted descending": "降序排列",
    "Not sorted": "未排序",
    "Select to sort ascending": "选择以按升序排列",
    "Select to sort descending": "选择以按降序排列",
    "Project share breakdown": "项目占比分布",
    "No attributed projects": "暂无归属项目",
    "Expand other projects": "展开其他项目",
    "Collapse other projects": "收起其他项目",
    "Dismiss %@": "关闭 %@",
    "Clear %@": "清除 %@",
    "%@ port": "%@ 端口",
    "%@ monthly cap": "%@ 月上限",
    "Select to inspect session": "选择以查看会话",
    "Selected": "已选中",
    "Review caps": "查看预算上限",
    "Budget notifications": "预算通知",
    "Notifications are blocked by macOS. Spend alerts will only appear in the popover until allowed.":
        "macOS 已阻止通知。在允许通知前，预算提醒仅会在弹窗中显示。",
    "Open Notification Settings": "打开通知设置",
    "Opens macOS Notification Settings to allow alerts for ZMeter.":
        "打开 macOS 通知设置以允许 ZMeter 发送提醒。",
    "Stored in USD": "以美元存储",
    "Daily budget exceeded": "每日预算已超出",
    "Daily budget near cap": "每日预算接近上限",
    "Monthly budget exceeded": "本月预算已超出",
    "Monthly budget near cap": "本月预算接近上限",
    "1 custom provider endpoint in this file will not be imported for security: %@. " +
        "Re-enter endpoints manually in Providers & Keys if needed.":
        "出于安全考虑，此文件中的 1 个自定义服务商接口不会被导入：%@。如需使用，请在“服务商与密钥”中手动重新填写。",
    "%d custom provider endpoints in this file will not be imported for security: %@. " +
        "Re-enter endpoints manually in Providers & Keys if needed.":
        "出于安全考虑，此文件中的 %d 个自定义服务商接口不会被导入：%@。如需使用，请在“服务商与密钥”中手动重新填写。",
    "This file specifies a different Keychain access setting. " +
        "Your current Mac's Keychain access preference will be preserved.":
        "此文件包含不同的钥匙串访问设置，导入时将保留当前 Mac 的钥匙串访问偏好。",
    "Branch %d": "分支 %d",
    "Organization": "组织",
    "Refresh organizations": "刷新组织列表",
    "Tracked workspace for 5h and 7d quota polling.": "用于 5 小时与 7 天配额轮询的工作区。",
    "API only": "仅 API",
    "Auto-detect": "自动检测",
    "Loading organizations…": "正在加载组织…",
    "Saved workspace unavailable — switched to %@": "已保存的工作区不可用 — 已切换至 %@",
    "Weekly usage report": "周度使用报告",
    "WEEKLY RECAP": "周度回顾",
    "MONTHLY RECAP": "月度回顾",
    "This week": "本周",
    "Last week": "上周",
    "This month": "本月",
    "Last month": "上月",
    "Top Agent": "主力 Agent",
    "Top Model": "主力模型",
    "Peak Day": "峰值日",
    "Cache Savings": "缓存读占比",
    "Export Interactive HTML": "导出交互式 HTML",
    "HTML report": "交互式 HTML 报告",
    "Weekly HTML report": "周度 HTML 报告",
    "Monthly HTML report": "月度 HTML 报告",
    "7-day pace (Mon–Sun)": "7 天节奏（周一–周日）",
    "Daily pace": "每日节奏",
    "No usage in this period": "该周期暂无用量",
    "Could not generate the interactive HTML report. Please try exporting again.":
        "无法生成交互式 HTML 报告，请重试导出。",
    "Select to inspect day details": "选择以查看当日明细",
    "Select to clear day selection": "选择以取消选中该日",
    "Select to inspect sessions": "选择以查看对应会话",
    "Select to choose date range": "选择以调整日期范围",
    "Inspect day": "查看单日",
    "Move focus": "切换焦点",
    "Clear selection or return to Sessions": "清除选中或返回会话",
    "Import from Zed": "从 Zed 导入",
    "Polls cloud.zed.dev using ZMeter Keychain token (non-interactive in background).":
        "使用 ZMeter 钥匙串令牌轮询 cloud.zed.dev（后台无交互弹窗）。",
    "Keychain access is disabled.": "钥匙串访问已禁用。",
    "No Zed credential found in macOS Keychain.": "在 macOS 钥匙串中未找到 Zed 凭据。",
    "Keychain access was canceled.": "已取消钥匙串访问。",
    "Failed to save imported Zed credential to Keychain.": "无法将导入的 Zed 凭据保存至钥匙串。",
    "Could not read Zed credential from Keychain (status %d).": "无法从钥匙串读取 Zed 凭据（状态码 %d）。",
    "Imported Zed credential from Keychain": "已从钥匙串导入 Zed 凭据",
    "Network proxy · Currency & FX · Refresh": "网络代理 · 货币与汇率 · 刷新",
    "Quota pace · Active hours · Schedule": "配额节奏 · 活跃时段 · 日程",
    "Daily & monthly caps · Budget alerts": "每日与每月上限 · 预算提醒",
    "Prevent sleep · Display sleep": "防止休眠 · 显示器休眠",
    "Quota readout · Layout · Status colors": "配额读数 · 布局 · 状态颜色",
    "Today card · Supplementary quotas": "今日卡片 · 补充配额",
    "Unhide hidden quota cards": "恢复已隐藏的配额卡片",
    "Credential storage · Disable Keychain": "凭据存储 · 禁用钥匙串",
    "API keys · Runtime env vars · Custom JSON endpoints": "API 密钥 · 运行时环境变量 · 自定义 JSON 端点",
    "Multi-account profiles · Active workspace": "多账号配置 · 当前工作区",
    "Local LLM endpoints · Proxy bypass": "本地模型端点 · 代理直连",
    "Local HTTP server · MCP port": "本地 HTTP 服务 · MCP 端口",
    "Export & import JSON settings": "导出与导入 JSON 设置",
    "Local plugins · Extension secrets": "本地插件 · 扩展密钥",
    "Model rates · Live pricing auto-sync": "模型费率 · 实时定价自动同步",
    "All Providers": "全部服务商",
    "ALL-PROVIDERS OVERVIEW": "全部服务商总览",
    "All-Providers overview": "全部服务商总览",
    "All-Providers overview (0)": "全部服务商总览（0）",
    "Overview style": "总览样式",
    "Bars": "进度条",
    "Rings": "环形图",
    "Sort providers": "服务商排序",
    "Next reset": "下次重置",
    "Sort providers by next reset": "按最早重置时间排序",
    "Rest when empty": "耗尽时休眠",
    "Dim depleted providers at 0% until quota recovers": "当服务商额度降至 0% 时淡化显示，直至刷新恢复",
    "RESTING": "休眠中",
    "Show anyway": "仍要显示",
    "Applies to app requests only; local addresses and CLI subprocesses bypass the proxy.":
        "仅适用于应用内请求；本地地址与 CLI 子进程会自动绕过代理。",
    "Reachable · %d ms": "可连通 · %d ms",
    "Proxy unreachable: connection refused.": "代理不可达：连接被拒绝。",
    "Proxy timed out after %d s.": "代理连接超时（%d 秒）。",
    "Proxy unreachable: host could not be reached.": "代理不可达：无法连接到主机。",
    "Could not resolve proxy host.": "无法解析代理主机名。",
    "Proxy test cancelled.": "代理测试已取消。",
    "Proxy unreachable.": "代理不可达。",
    "Proxy unreachable: %@": "代理不可达：%@",
    "Test proxy": "测试代理",
    "Auto: 1 min on power, 3 min on battery (3× slower when idle, 30 min in Low Power Mode or thermal pressure)":
        "自动：插电 1 分钟、电池 3 分钟（空闲时降至 3 倍间隔，低电量模式或温控压力下为 30 分钟）",
    "Low Power Mode active · Auto refresh slowed to 30 min, agent scans paused":
        "已开启低电量模式 · 自动刷新降至 30 分钟，已暂停 Agent 扫描",
    "Thermal pressure active · Auto refresh slowed to 30 min, agent scans paused":
        "系统处于温控压力 · 自动刷新降至 30 分钟，已暂停 Agent 扫描",
    "Low Power Mode & thermal pressure · Auto refresh slowed to 30 min, agent scans paused":
        "低电量模式与温控压力 · 自动刷新降至 30 分钟，已暂停 Agent 扫描",
    "Auto refresh slowed to 30 min": "自动刷新已降至 30 分钟",
    "Low Power Mode is active. Background agent scans are paused.":
        "当前处于低电量模式，后台 Agent 扫描已暂停。",
    "High thermal pressure detected. Background agent scans are paused.":
        "检测到较高系统温控压力，后台 Agent 扫描已暂停。",
    "Low Power Mode and thermal pressure are active. Background agent scans are paused.":
        "当前处于低电量模式且存在温控压力，后台 Agent 扫描已暂停。",
    "Refresh now": "立即刷新",
    "Keychain access disabled": "钥匙串访问已禁用",
    "Keychain access is disabled by ZMETER_DISABLE_KEYCHAIN_ACCESS. Unset it to save keys in macOS Keychain.":
        "钥匙串访问已被 ZMETER_DISABLE_KEYCHAIN_ACCESS 禁用。取消该环境变量即可将密钥保存到 macOS 钥匙串。",
    "Keychain access is disabled. Enable Keychain access to save API keys.":
        "钥匙串访问已禁用。启用钥匙串访问以保存 API 密钥。",
    "Keychain access is disabled. Enable Keychain access to test this profile.":
        "钥匙串访问已禁用。启用钥匙串访问以测试此账号配置。",
    "Keychain access is disabled — removing this profile cannot clear its saved Keychain key.":
        "钥匙串访问已禁用 — 删除此账号配置无法清除其已保存的钥匙串密钥。"
]
