import CryptoKit
import Foundation

extension ReportHTMLExporter {
    static var inlineScriptSHA256Base64: String {
        Data(SHA256.hash(data: Data(inlineScript.utf8))).base64EncodedString()
    }

    static var contentSecurityPolicy: String {
        [
            "default-src 'none'",
            "img-src 'none'",
            "connect-src 'none'",
            "font-src 'none'",
            "frame-src 'none'",
            "object-src 'none'",
            "base-uri 'none'",
            "form-action 'none'",
            "style-src 'unsafe-inline'",
            "script-src 'sha256-\(inlineScriptSHA256Base64)'"
        ].joined(separator: "; ")
    }

    static func renderDocument(
        report: some ReportData,
        payload: HTMLPayload,
        escapedJSON: String
    ) -> String {
        let lang = escapeHTML(payload.lang)
        let title = escapeHTML("\(payload.eyebrow) · \(payload.title)")
        let csp = contentSecurityPolicy
        return """
        <!DOCTYPE html>
        <html lang="\(lang)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <title>\(title)</title>
        <style>
        \(inlineCSS)
        </style>
        </head>
        <body>
        <div class="page">
        \(renderHeaderHTML(payload: payload))
        \(renderKPIGridHTML(payload: payload))
        \(renderInteractiveSectionHTML(payload: payload))
        \(renderTablesSectionHTML(payload: payload))
        \(renderNoScriptHTML(report: report, payload: payload))
        </div>
        <script type="application/json" id="zmeter-report-data">\(escapedJSON)</script>
        <script>\(inlineScript)</script>
        </body>
        </html>
        """
    }

    private static func renderHeaderHTML(payload: HTMLPayload) -> String {
        let deltaPill: String
        if let badge = payload.deltaBadge {
            let tone = payload.deltaNeutral ? "neutral" : (payload.deltaPositive ? "positive" : "decline")
            deltaPill = #"<span class="delta-pill \#(tone)">\#(escapeHTML(badge))</span>"#
        } else {
            deltaPill = ""
        }
        return """
        <header class="topbar">
          <div class="title-block">
            <div class="eyebrow-row">
              <span class="eyebrow">\(escapeHTML(payload.eyebrow))</span>
              <span class="offline-pill">\(escapeHTML(payload.labels.offline))</span>
              <span class="stamp">\(escapeHTML(payload.generatedLabel))</span>
            </div>
            <div class="title-row">
              <h1>\(escapeHTML(payload.title))</h1>
              \(deltaPill)
            </div>
          </div>
          \(renderHeaderControlsHTML(labels: payload.labels))
        </header>
        """
    }

    private static func renderHeaderControlsHTML(labels: HTMLLabels) -> String {
        let themeLabel = escapeHTML(labels.toggleTheme)
        return """
        <div class="controls js-only">
          <div class="segmented" role="group" aria-label="Unit">
            <button type="button" class="seg-btn active" data-metric="tokens">
              \(escapeHTML(labels.tokens))
            </button>
            <button type="button" class="seg-btn" data-metric="messages">
              \(escapeHTML(labels.messages))
            </button>
          </div>
          <div class="segmented" role="group" aria-label="Grouping">
            <button type="button" class="seg-btn active" data-group="agent">
              \(escapeHTML(labels.byAgent))
            </button>
            <button type="button" class="seg-btn" data-group="model">
              \(escapeHTML(labels.byModel))
            </button>
          </div>
          <button type="button" id="theme-switch" class="icon-btn"
                  aria-label="\(themeLabel)" title="\(themeLabel)">
            <svg viewBox="0 0 24 24" width="16" height="16" fill="none"
                 stroke="currentColor" stroke-width="2" stroke-linecap="round"
                 stroke-linejoin="round" aria-hidden="true">
              <path d="M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z"></path>
            </svg>
          </button>
        </div>
        """
    }

    private static func renderKPIGridHTML(payload: HTMLPayload) -> String {
        let topAgentVal = if let name = payload.topAgentName, let share = payload.topAgentShare {
            "\(name) (\(share)%)"
        } else {
            "—"
        }
        let topModelVal = payload.topModelName ?? "—"
        let peakVal = if let label = payload.peakDayLabel, payload.peakDayTokens > 0 {
            "\(label) · \(Fmt.tokens(payload.peakDayTokens))"
        } else {
            "—"
        }
        let cacheVal = if let pct = payload.cacheReadPercent {
            "\(pct)% \(payload.labels.cacheReadSuffix)"
        } else {
            "—"
        }
        return """
        <section class="kpi-grid" aria-label="Summary">
          <div class="kpi-card">
            <div class="kpi-label">\(escapeHTML(payload.labels.totalTokens))</div>
            <div class="kpi-value tabular">\(escapeHTML(Fmt.tokens(payload.totalTokens)))</div>
          </div>
          <div class="kpi-card">
            <div class="kpi-label">\(escapeHTML(payload.labels.topAgent))</div>
            <div class="kpi-value truncate">\(escapeHTML(topAgentVal))</div>
          </div>
          <div class="kpi-card">
            <div class="kpi-label">\(escapeHTML(payload.labels.topModel))</div>
            <div class="kpi-value truncate">\(escapeHTML(topModelVal))</div>
          </div>
          <div class="kpi-card">
            <div class="kpi-label">\(escapeHTML(payload.labels.peakDay))</div>
            <div class="kpi-value tabular">\(escapeHTML(peakVal))</div>
          </div>
          <div class="kpi-card">
            <div class="kpi-label">\(escapeHTML(payload.labels.cacheSavings))</div>
            <div class="kpi-value accent-green tabular">\(escapeHTML(cacheVal))</div>
          </div>
        </section>
        """
    }

    private static func renderInteractiveSectionHTML(payload: HTMLPayload) -> String {
        """
        <section class="card main-grid js-only">
          <div class="chart-pane">
            <div class="chart-head">
              <div>
                <h2 id="chart-title">\(escapeHTML(payload.labels.dailyTokensByAgent))</h2>
                <p class="sub">\(escapeHTML(payload.labels.clickBarHint))</p>
              </div>
              <div id="chart-legend" class="legend"></div>
            </div>
            <div id="daily-chart-host" class="chart-host"></div>
          </div>
          <aside class="drilldown-pane" id="drilldown-pane">
            <div class="drilldown-head">
              <h3 id="drilldown-title">—</h3>
              <span id="drilldown-total" class="drilldown-total tabular"></span>
            </div>
            <div class="drilldown-section">
              <div class="section-cap">\(escapeHTML(payload.labels.byAgent))</div>
              <div id="drilldown-agents" class="kv-list"></div>
            </div>
            <div class="drilldown-section divider">
              <div class="section-cap">\(escapeHTML(payload.labels.byModel))</div>
              <div id="drilldown-models" class="kv-list"></div>
            </div>
            <div class="drilldown-section divider" id="hourly-section" hidden>
              <div class="hourly-head">
                <span class="section-cap">\(escapeHTML(payload.labels.hourlyActivity))</span>
                <span id="hourly-peak" class="section-cap tabular"></span>
              </div>
              <div id="hourly-chart-host" class="hourly-host"></div>
            </div>
          </aside>
        </section>
        """
    }

    private static func renderTablesSectionHTML(payload: HTMLPayload) -> String {
        let agentTotalText = "\(Fmt.tokens(payload.totalTokens)) \(payload.labels.totalSuffix)"
        let modelCountText = "\(payload.models.count) \(payload.labels.activeSuffix)"
        let agentCol = escapeHTML(payload.labels.agentCol)
        let modelCol = escapeHTML(payload.labels.modelCol)
        let tokensCol = escapeHTML(payload.labels.tokens)
        let daysCol = escapeHTML(payload.labels.activeDaysCol)
        let cacheCol = escapeHTML(payload.labels.cacheReadCol)
        let shareCol = escapeHTML(payload.labels.shareCol)
        return """
        <section class="tables-grid js-only">
          <div class="card">
            <div class="table-head">
              <h3>\(escapeHTML(payload.labels.agentDetail))</h3>
              <span class="sub tabular" id="agent-table-meta">\(escapeHTML(agentTotalText))</span>
            </div>
            <table id="agent-table">
              <thead>
                <tr>
                  <th class="sortable" data-sort="name">\(agentCol) <span class="sort-ind"></span></th>
                  <th class="sortable num" data-sort="tokens">\(tokensCol) <span class="sort-ind">▼</span></th>
                  <th class="sortable num" data-sort="activeDays">\(daysCol) <span class="sort-ind"></span></th>
                  <th class="sortable num" data-sort="share">\(shareCol) <span class="sort-ind"></span></th>
                </tr>
              </thead>
              <tbody id="agent-tbody"></tbody>
            </table>
          </div>
          <div class="card">
            <div class="table-head">
              <h3>\(escapeHTML(payload.labels.modelDetail))</h3>
              <span class="sub tabular">\(escapeHTML(modelCountText))</span>
            </div>
            <table id="model-table">
              <thead>
                <tr>
                  <th class="sortable" data-sort="model">\(modelCol) <span class="sort-ind"></span></th>
                  <th class="sortable num" data-sort="tokens">\(tokensCol) <span class="sort-ind">▼</span></th>
                  <th class="sortable num" data-sort="cacheRead">\(cacheCol) <span class="sort-ind"></span></th>
                  <th class="sortable num" data-sort="share">\(shareCol) <span class="sort-ind"></span></th>
                </tr>
              </thead>
              <tbody id="model-tbody"></tbody>
            </table>
          </div>
        </section>
        """
    }

    private static func renderNoScriptHTML(report: some ReportData, payload: HTMLPayload) -> String {
        let agentRows = renderNoScriptAgentRows(payload.agents)
        let modelRows = renderNoScriptModelRows(payload.models)
        let labels = payload.labels
        return """
        <noscript>
          <style>.js-only{display:none!important;}</style>
          <div class="noscript-banner">\(escapeHTML(labels.noscriptNotice))</div>
          <section class="tables-grid">
            <div class="card">
              <div class="table-head">
                <h3>\(escapeHTML(labels.agentDetail))</h3>
                <span class="sub tabular">\(escapeHTML(Fmt.tokens(report.tokens)))</span>
              </div>
              <table>
                <thead>
                  <tr>
                    <th>\(escapeHTML(labels.agentCol))</th>
                    <th class="num">\(escapeHTML(labels.tokens))</th>
                    <th class="num">\(escapeHTML(labels.activeDaysCol))</th>
                    <th class="num">\(escapeHTML(labels.shareCol))</th>
                  </tr>
                </thead>
                <tbody>\(agentRows)</tbody>
              </table>
            </div>
            <div class="card">
              <div class="table-head">
                <h3>\(escapeHTML(labels.modelDetail))</h3>
                <span class="sub tabular">\(payload.models.count)</span>
              </div>
              <table>
                <thead>
                  <tr>
                    <th>\(escapeHTML(labels.modelCol))</th>
                    <th class="num">\(escapeHTML(labels.tokens))</th>
                    <th class="num">\(escapeHTML(labels.cacheReadCol))</th>
                    <th class="num">\(escapeHTML(labels.shareCol))</th>
                  </tr>
                </thead>
                <tbody>\(modelRows)</tbody>
              </table>
            </div>
          </section>
        </noscript>
        """
    }

    private static func renderNoScriptAgentRows(_ rows: [HTMLAgentRow]) -> String {
        rows.map { row in
            let pct = Int((row.share * 100).rounded())
            return """
            <tr>
              <td>\(escapeHTML(row.name))</td>
              <td class="num tabular">\(escapeHTML(Fmt.tokens(row.tokens)))</td>
              <td class="num tabular">\(row.activeDays)</td>
              <td class="num tabular">\(pct)%</td>
            </tr>
            """
        }.joined(separator: "\n")
    }

    private static func renderNoScriptModelRows(_ rows: [HTMLModelRow]) -> String {
        rows.map { row in
            let pct = Int((row.share * 100).rounded())
            return """
            <tr>
              <td>\(escapeHTML(row.model))</td>
              <td class="num tabular">\(escapeHTML(Fmt.tokens(row.tokens)))</td>
              <td class="num tabular">\(escapeHTML(Fmt.tokens(row.cacheRead)))</td>
              <td class="num tabular">\(pct)%</td>
            </tr>
            """
        }.joined(separator: "\n")
    }
}
