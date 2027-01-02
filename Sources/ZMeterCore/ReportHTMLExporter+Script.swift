import Foundation

extension ReportHTMLExporter {
    static var inlineScript: String {
        scriptChartsPart + "\n" + scriptTablesAndControlsPart
    }

    private static let scriptChartsPart: String = """
    (function () {
      const dataEl = document.getElementById("zmeter-report-data");
      if (!dataEl) return;
      const DATA = JSON.parse(dataEl.textContent || "{}");
      const SVG_NS = "http://www.w3.org/2000/svg";

      const state = {
        metric: "tokens",
        group: "agent",
        selectedDate: pickInitialDate(DATA.days || []),
        agentSort: { key: "tokens", dir: -1 },
        modelSort: { key: "tokens", dir: -1 }
      };

      function pickInitialDate(days) {
        let best = null;
        for (const d of days) {
          if (!d.upcoming && d.tokens > 0) {
            if (!best || d.tokens > best.tokens) best = d;
          }
        }
        if (best) return best.date;
        return days.length ? days[0].date : null;
      }

      function fmtTokens(n) {
        const val = Number(n) || 0;
        const abs = Math.abs(val);
        if (abs < 1000) return String(Math.round(val));
        if (abs < 1e6) return (val / 1e3).toFixed(1) + "K";
        if (abs < 1e8) return (val / 1e6).toFixed(2).replace(/\\.00$/, "") + "M";
        if (abs < 1e9) return Math.round(val / 1e6) + "M";
        return (val / 1e9).toFixed(2) + "B";
      }

      function fmtCount(n) {
        return Number(n || 0).toLocaleString();
      }

      function fmtMetric(n) {
        return state.metric === "messages" ? fmtCount(n) : fmtTokens(n);
      }

      function svgEl(tag, attrs) {
        const el = document.createElementNS(SVG_NS, tag);
        if (attrs) {
          for (const [k, v] of Object.entries(attrs)) {
            el.setAttribute(k, String(v));
          }
        }
        return el;
      }

      function colorForSeries(id, idx) {
        const palette = DATA.palette || ["#2563eb", "#006c49", "#bc4800"];
        if (state.group === "agent") {
          const found = (DATA.agents || []).find(a => a.id === id);
          if (found && found.color) return found.color;
        } else {
          const found = (DATA.models || []).find(m => m.model === id);
          if (found && found.color) return found.color;
        }
        return palette[idx % palette.length];
      }

      function seriesForDay(day) {
        const raw = state.group === "model" && day.byModel && day.byModel.length
          ? day.byModel
          : (day.byAgent || []);
        const dayTotal = state.metric === "messages" ? (day.messages || 0) : (day.tokens || 0);
        if (state.metric !== "messages") {
          return { total: dayTotal, items: raw.map(s => ({ id: s.id, label: s.label, val: s.tokens })) };
        }
        const tokSum = raw.reduce((acc, s) => acc + (s.tokens || 0), 0);
        if (tokSum <= 0 || dayTotal <= 0) return { total: dayTotal, items: [] };
        return {
          total: dayTotal,
          items: raw.map(s => ({ id: s.id, label: s.label, val: dayTotal * (s.tokens / tokSum) }))
        };
      }

      function updateChartTitle() {
        const L = DATA.labels || {};
        const el = document.getElementById("chart-title");
        if (!el) return;
        if (state.metric === "tokens" && state.group === "agent") el.textContent = L.dailyTokensByAgent || "";
        else if (state.metric === "tokens") el.textContent = L.dailyTokensByModel || "";
        else if (state.group === "agent") el.textContent = L.dailyMessagesByAgent || "";
        else el.textContent = L.dailyMessagesByModel || "";
      }

      function renderLegend() {
        const host = document.getElementById("chart-legend");
        if (!host) return;
        host.textContent = "";
        const source = state.group === "model"
          ? (DATA.models || []).slice(0, 4).map((m, i) => ({
              label: m.model, color: m.color || colorForSeries(m.model, i)
            }))
          : (DATA.agents || []).slice(0, 4).map((a, i) => ({
              label: a.name, color: a.color || colorForSeries(a.id, i)
            }));
        for (const item of source) {
          const span = document.createElement("span");
          span.className = "legend-item";
          const dot = document.createElement("span");
          dot.className = "legend-dot";
          dot.style.background = item.color;
          span.appendChild(dot);
          span.appendChild(document.createTextNode(item.label));
          host.appendChild(span);
        }
      }

      function renderDailyChart() {
        const host = document.getElementById("daily-chart-host");
        if (!host) return;
        host.textContent = "";
        const days = DATA.days || [];
        if (!days.length) return;

        const computed = days.map(d => ({ day: d, s: seriesForDay(d) }));
        const maxVal = Math.max(1, ...computed.map(c => c.s.total));
        const width = Math.max(460, days.length * (DATA.isWeekly ? 66 : 22));
        const height = 210;
        const topPad = 24;
        const bottomPad = 26;
        const plotH = height - topPad - bottomPad;
        const step = width / days.length;
        const barW = Math.min(34, Math.max(8, step * 0.56));

        const svg = svgEl("svg", { viewBox: "0 0 " + width + " " + height, role: "img" });
        svg.appendChild(svgEl("line", {
          x1: 0, y1: height - bottomPad, x2: width, y2: height - bottomPad,
          stroke: "var(--border)", "stroke-width": 1
        }));

        computed.forEach(({ day, s }, idx) => {
          const g = svgEl("g", {
            class: "day-col" + (day.upcoming ? " upcoming" : ""),
            tabindex: "0",
            role: "button",
            "data-date": day.date,
            "aria-label": day.longLabel + " " + fmtMetric(s.total)
          });
          const cx = idx * step + step / 2;
          const x = cx - barW / 2;
          const isSelected = day.date === state.selectedDate;
          const barH = day.upcoming
            ? Math.max(14, plotH * 0.28)
            : (s.total > 0 ? Math.max(6, (s.total / maxVal) * plotH) : 3);
          const yTop = height - bottomPad - barH;

          if (isSelected) {
            g.appendChild(svgEl("rect", {
              x: x - 4, y: yTop - 4, width: barW + 8, height: barH + 8,
              rx: 7, fill: "none", stroke: "var(--primary)", "stroke-width": 2
            }));
          }

          if (day.upcoming || s.total <= 0) {
            g.appendChild(svgEl("rect", {
              x: x, y: yTop, width: barW, height: barH,
              rx: 5, fill: "var(--border)"
            }));
          } else {
            let cursorY = height - bottomPad;
            const items = s.items.length ? s.items : [{ id: "_all", label: "", val: s.total }];
            items.slice().reverse().forEach((seg, segIdx) => {
              const segH = Math.max(1, (seg.val / s.total) * barH);
              cursorY -= segH;
              g.appendChild(svgEl("rect", {
                x: x, y: cursorY, width: barW, height: segH + 0.4,
                rx: segIdx === items.length - 1 ? 4 : 0,
                fill: colorForSeries(seg.id, segIdx)
              }));
            });
          }

          if (DATA.isWeekly || isSelected || days.length <= 14) {
            const valLabel = svgEl("text", {
              x: cx, y: Math.max(12, yTop - 7),
              "text-anchor": "middle", "font-size": 10.5,
              "font-weight": isSelected ? "700" : "500",
              fill: isSelected ? "var(--primary)" : "var(--muted)"
            });
            valLabel.textContent = day.upcoming ? "—" : (s.total > 0 ? fmtMetric(s.total) : "0");
            g.appendChild(valLabel);
          }

          if (DATA.isWeekly || idx % 3 === 0 || idx === days.length - 1 || isSelected) {
            const xLabel = svgEl("text", {
              x: cx, y: height - 8,
              "text-anchor": "middle", "font-size": 11,
              "font-weight": isSelected ? "700" : "500",
              fill: isSelected ? "var(--primary)" : "var(--muted)"
            });
            xLabel.textContent = day.shortLabel;
            g.appendChild(xLabel);
          }

          const selectDay = () => {
            state.selectedDate = day.date;
            renderDailyChart();
            renderDrillDown();
          };
          g.addEventListener("click", selectDay);
          g.addEventListener("keydown", e => {
            if (e.key === "Enter" || e.key === " ") {
              e.preventDefault();
              selectDay();
            }
          });
          svg.appendChild(g);
        });
        host.appendChild(svg);
      }
    """
}
