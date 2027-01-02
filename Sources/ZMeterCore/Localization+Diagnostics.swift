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
    "Bonus": "赠送额度",
    "Add-on": "加量包",
    "Overage": "超额",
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
    "%d failed": "%d 项失败"
]
