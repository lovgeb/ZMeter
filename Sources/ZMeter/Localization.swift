import Foundation

/// Minimal localization: Chinese UI when the system's preferred language is
/// Chinese, English otherwise. `L(_:)` translates a fixed English key.
let prefersChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true

func L(_ en: String) -> String {
    guard prefersChinese else { return en }
    return zhMap[en] ?? en
}

private let zhMap: [String: String] = [
    "Token Usage": "Token 用量",
    "TODAY · ALL AGENTS": "今日 · 全部 Agent",
    "est. cost": "估算费用",
    "in": "输入",
    "out": "输出",
    "cache": "缓存",
    "msgs": "条消息",
    "LAST 30 DAYS": "近 30 天",
    "total tokens": "总 token",
    "active days": "活跃天数",
    "total cost": "总费用",
    "max day": "单日最高",
    "MODELS": "模型",
    "Usage": "用量",
    "Cost": "费用",
    "in (legend)": "输入",
    "out (legend)": "输出",
    "cache (legend)": "缓存",
    "cacheW (legend)": "缓存写",
    "reason (legend)": "推理",
    "Show less": "收起",
    "Week": "本周",
    "Month": "本月",
    "Scanning agent sessions…": "正在扫描 Agent 会话…",
    "Launch at Login": "登录时启动",
    "Quit": "退出",
    "Refresh Now": "立即刷新",
    "Open TUI in Terminal": "在终端打开 TUI",
    "Quit ZMeter": "退出 ZMeter",
    "resets": "重置",
    "idle": "闲置",
    "today": "今日",
    "Model": "模型",
    "tok": "token",
    "all": "累计",
    "OpenRouter reference rates": "按 OpenRouter 参考价计",
    "ref in/out per M": "参考价（每百万输入/输出）：",
    "WORKING NOW": "正在工作",
    "All agents idle": "所有 Agent 空闲",
    "this hour": "本小时",
    "Export reports": "导出报表（图片 / CSV）",
    "Monthly image": "月度图片报表",
    "Yearly image": "年度图片报表",
    "CSV detail": "CSV 明细表",
    "All months": "全部月份",
    "All years": "全部年份",
    "Monthly usage report": "月度用量报表",
    "Yearly usage report": "年度用量报表",
    "generated at": "生成于",
    "Daily tokens by agent": "每日 Token · 按 Agent",
    "Monthly tokens by agent": "每月 Token · 按 Agent",
    "Agent detail": "Agent 明细",
    "Model detail": "模型明细",
    "Agent": "Agent",
]
