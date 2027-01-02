import Foundation

extension ReportHTMLExporter {
    static let inlineCSS: String = """
    :root {
      --bg: #f4f7fc;
      --surface: #ffffff;
      --surface-soft: #eff4ff;
      --border: #d5dce8;
      --border-soft: #e6ecf5;
      --ink: #0b1c30;
      --muted: #526074;
      --primary: #2563eb;
      --primary-strong: #004ac6;
      --green: #006c49;
      --green-bg: rgba(108, 248, 187, 0.36);
      --decline-fg: #4b5563;
      --decline-bg: rgba(100, 116, 139, 0.14);
      --shadow: 0 10px 28px rgba(11, 28, 48, 0.06);
    }
    @media (prefers-color-scheme: dark) {
      :root:not([data-theme="light"]) {
        --bg: #0c1220;
        --surface: #141d2e;
        --surface-soft: #1a253a;
        --border: #2a3954;
        --border-soft: #223048;
        --ink: #edf2ff;
        --muted: #9aa8c2;
        --primary: #60a5fa;
        --primary-strong: #93c5fd;
        --green: #4edea3;
        --green-bg: rgba(78, 222, 163, 0.16);
        --decline-fg: #cbd5e1;
        --decline-bg: rgba(148, 163, 184, 0.18);
        --shadow: 0 12px 32px rgba(0, 0, 0, 0.35);
      }
    }
    :root[data-theme="dark"] {
      --bg: #0c1220;
      --surface: #141d2e;
      --surface-soft: #1a253a;
      --border: #2a3954;
      --border-soft: #223048;
      --ink: #edf2ff;
      --muted: #9aa8c2;
      --primary: #60a5fa;
      --primary-strong: #93c5fd;
      --green: #4edea3;
      --green-bg: rgba(78, 222, 163, 0.16);
      --decline-fg: #cbd5e1;
      --decline-bg: rgba(148, 163, 184, 0.18);
      --shadow: 0 12px 32px rgba(0, 0, 0, 0.35);
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--ink);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", system-ui, sans-serif;
      font-size: 14px;
      line-height: 1.45;
      -webkit-font-smoothing: antialiased;
    }
    .page { max-width: 1080px; margin: 0 auto; padding: 24px 20px 40px; }
    .tabular { font-variant-numeric: tabular-nums; }
    .truncate { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .topbar {
      display: flex; flex-wrap: wrap; align-items: flex-end;
      justify-content: space-between; gap: 14px; margin-bottom: 18px;
    }
    .eyebrow-row { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
    .eyebrow {
      font-size: 11px; font-weight: 700; letter-spacing: 0.06em;
      color: var(--muted);
    }
    .offline-pill {
      font-size: 11px; font-weight: 600; color: var(--green);
      background: var(--green-bg); padding: 2px 8px; border-radius: 999px;
    }
    .stamp { font-size: 11px; color: var(--muted); }
    .title-row { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; margin-top: 4px; }
    h1 { margin: 0; font-size: 24px; font-weight: 700; letter-spacing: -0.02em; }
    h2 { margin: 0; font-size: 16px; font-weight: 600; }
    h3 { margin: 0; font-size: 15px; font-weight: 600; }
    .sub { margin: 2px 0 0; font-size: 12px; color: var(--muted); }
    .delta-pill {
      display: inline-flex; align-items: center; padding: 3px 10px;
      border-radius: 999px; font-size: 12px; font-weight: 600;
    }
    .delta-pill.positive { background: var(--green-bg); color: var(--green); }
    .delta-pill.decline, .delta-pill.neutral { background: var(--decline-bg); color: var(--decline-fg); }
    .controls { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
    .segmented {
      display: inline-flex; background: var(--surface-soft);
      border: 1px solid var(--border); border-radius: 9px; padding: 2px; gap: 2px;
    }
    .seg-btn {
      border: 1px solid transparent; background: transparent; color: var(--muted);
      font: inherit; font-size: 12px; font-weight: 500;
      padding: 5px 10px; border-radius: 7px; cursor: pointer;
    }
    .seg-btn.active {
      background: var(--surface); color: var(--ink);
      border-color: var(--border); box-shadow: 0 1px 2px rgba(0, 0, 0, 0.06);
    }
    .icon-btn {
      border: 1px solid var(--border); background: var(--surface); color: var(--muted);
      border-radius: 9px; width: 32px; height: 32px;
      display: inline-flex; align-items: center; justify-content: center; cursor: pointer;
    }
    .icon-btn:hover { color: var(--ink); background: var(--surface-soft); }
    .kpi-grid {
      display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr));
      gap: 10px; margin-bottom: 16px;
    }
    .kpi-card {
      background: var(--surface); border: 1px solid var(--border);
      border-radius: 12px; padding: 12px 14px;
    }
    .kpi-label { font-size: 11px; font-weight: 600; color: var(--muted); }
    .kpi-value { margin-top: 4px; font-size: 17px; font-weight: 700; }
    .accent-green { color: var(--green); }
    .card {
      background: var(--surface); border: 1px solid var(--border);
      border-radius: 14px; padding: 18px; box-shadow: var(--shadow);
    }
    .main-grid {
      display: grid; grid-template-columns: minmax(0, 7fr) minmax(0, 5fr);
      gap: 20px; margin-bottom: 16px;
    }
    @media (max-width: 820px) { .main-grid { grid-template-columns: 1fr; } }
    .chart-head {
      display: flex; flex-wrap: wrap; align-items: flex-start;
      justify-content: space-between; gap: 10px; margin-bottom: 12px;
    }
    .legend { display: flex; flex-wrap: wrap; gap: 10px; font-size: 11px; color: var(--muted); }
    .legend-item { display: inline-flex; align-items: center; gap: 5px; }
    .legend-dot { width: 9px; height: 9px; border-radius: 2px; display: inline-block; }
    .chart-host { width: 100%; overflow-x: auto; }
    .chart-host svg { display: block; width: 100%; height: auto; }
    .day-col { cursor: pointer; }
    .day-col.upcoming { opacity: 0.35; }
    .drilldown-pane {
      background: var(--surface-soft); border: 1px solid var(--border);
      border-radius: 12px; padding: 14px 16px;
      display: flex; flex-direction: column; justify-content: space-between; gap: 12px;
    }
    .drilldown-head { display: flex; align-items: baseline; justify-content: space-between; gap: 8px; }
    .drilldown-total { font-size: 14px; font-weight: 700; color: var(--primary); }
    .section-cap { font-size: 11px; font-weight: 600; color: var(--muted); margin-bottom: 6px; }
    .divider { border-top: 1px solid var(--border); padding-top: 10px; }
    .kv-list { display: flex; flex-direction: column; gap: 6px; }
    .kv-row { display: flex; align-items: center; justify-content: space-between; gap: 10px; font-size: 13px; }
    .kv-val { font-weight: 600; }
    .hourly-head { display: flex; align-items: center; justify-content: space-between; }
    .hourly-host svg { display: block; width: 100%; height: 42px; }
    .tables-grid {
      display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 16px;
    }
    @media (max-width: 780px) { .tables-grid { grid-template-columns: 1fr; } }
    .table-head {
      display: flex; align-items: baseline; justify-content: space-between;
      gap: 8px; margin-bottom: 10px;
    }
    table { width: 100%; border-collapse: collapse; font-size: 13px; }
    th {
      text-align: left; font-size: 11px; font-weight: 600; color: var(--muted);
      padding: 8px 6px; border-bottom: 1px solid var(--border); user-select: none;
    }
    th.sortable { cursor: pointer; }
    th.sortable:hover { color: var(--ink); }
    th.num, td.num { text-align: right; }
    td { padding: 9px 6px; border-bottom: 1px solid var(--border-soft); }
    tbody tr:last-child td { border-bottom: none; }
    .share-cell { display: inline-flex; align-items: center; justify-content: flex-end; gap: 8px; }
    .share-track {
      width: 56px; height: 6px; border-radius: 999px;
      background: var(--surface-soft); overflow: hidden; display: inline-block;
    }
    .share-fill { height: 100%; border-radius: 999px; display: block; }
    .noscript-banner {
      margin-bottom: 14px; padding: 10px 14px; border-radius: 10px;
      background: var(--surface-soft); border: 1px solid var(--border);
      font-size: 12px; color: var(--muted);
    }
    """
}
