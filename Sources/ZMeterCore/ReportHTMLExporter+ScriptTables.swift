import Foundation

extension ReportHTMLExporter {
    static let scriptTablesAndControlsPart: String = """
      function renderDrillDown() {
        const days = DATA.days || [];
        const day = days.find(d => d.date === state.selectedDate) || days[0];
        if (!day) return;
        const L = DATA.labels || {};
        const titleEl = document.getElementById("drilldown-title");
        const totalEl = document.getElementById("drilldown-total");
        const agentsEl = document.getElementById("drilldown-agents");
        const modelsEl = document.getElementById("drilldown-models");
        const hourlySec = document.getElementById("hourly-section");
        const hourlyHost = document.getElementById("hourly-chart-host");
        const hourlyPeak = document.getElementById("hourly-peak");

        if (titleEl) titleEl.textContent = day.longLabel + " " + (L.drillDownSuffix || "");
        const metricTotal = state.metric === "messages" ? day.messages : day.tokens;
        if (totalEl) totalEl.textContent = day.upcoming ? "—" : fmtMetric(metricTotal);

        fillKVList(agentsEl, day.byAgent || [], day.tokens, true, L.noData);
        fillKVList(modelsEl, day.byModel || [], day.tokens, false, L.noData);

        if (hourlySec && hourlyHost && hourlyPeak) {
          if (day.hourly && day.hourly.length === 24 && day.hourly.some(v => v > 0)) {
            hourlySec.hidden = false;
            renderHourlySVG(hourlyHost, hourlyPeak, day.hourly, L.peakPrefix || "Peak");
          } else {
            hourlySec.hidden = true;
            hourlyHost.textContent = "";
          }
        }
      }

      function fillKVList(container, items, totalTokens, showPercent, emptyText) {
        if (!container) return;
        container.textContent = "";
        if (!items.length) {
          const empty = document.createElement("div");
          empty.className = "sub";
          empty.textContent = emptyText || "No activity";
          container.appendChild(empty);
          return;
        }
        for (const item of items.slice(0, 6)) {
          const row = document.createElement("div");
          row.className = "kv-row";
          const name = document.createElement("span");
          name.className = "truncate";
          name.textContent = item.label;
          const val = document.createElement("span");
          val.className = "kv-val tabular";
          const pct = totalTokens > 0 ? Math.round((item.tokens / totalTokens) * 100) : 0;
          val.textContent = showPercent
            ? fmtTokens(item.tokens) + " (" + pct + "%)"
            : fmtTokens(item.tokens);
          row.appendChild(name);
          row.appendChild(val);
          container.appendChild(row);
        }
      }

      function renderHourlySVG(host, peakEl, slots, peakPrefix) {
        host.textContent = "";
        let maxVal = 0;
        let peakHour = 0;
        slots.forEach((v, h) => {
          if (v > maxVal) { maxVal = v; peakHour = h; }
        });
        peakEl.textContent = peakPrefix + " " + String(peakHour).padStart(2, "0") + ":00";
        const w = 240;
        const h = 38;
        const svg = svgEl("svg", { viewBox: "0 0 " + w + " " + h, role: "img" });
        const step = w / 24;
        const barW = step - 2;
        slots.forEach((v, hour) => {
          const bh = maxVal > 0 ? Math.max(2, (v / maxVal) * (h - 2)) : 2;
          const opacity = maxVal > 0 ? (0.2 + 0.8 * (v / maxVal)) : 0.2;
          svg.appendChild(svgEl("rect", {
            x: hour * step + 1,
            y: h - bh,
            width: barW,
            height: bh,
            rx: 2,
            fill: "var(--primary)",
            "fill-opacity": opacity.toFixed(2)
          }));
        });
        host.appendChild(svg);
      }

      function sortRows(rows, sortState) {
        const key = sortState.key;
        const dir = sortState.dir;
        return rows.slice().sort((a, b) => {
          const av = a[key];
          const bv = b[key];
          if (typeof av === "string" || typeof bv === "string") {
            return String(av || "").localeCompare(String(bv || "")) * dir;
          }
          return ((Number(av) || 0) - (Number(bv) || 0)) * dir;
        });
      }

      function renderAgentTable() {
        const tbody = document.getElementById("agent-tbody");
        if (!tbody) return;
        tbody.textContent = "";
        const rows = sortRows(DATA.agents || [], state.agentSort);
        for (const r of rows) {
          const tr = document.createElement("tr");
          const tdName = document.createElement("td");
          tdName.textContent = r.name;
          const tdMetric = document.createElement("td");
          tdMetric.className = "num tabular";
          tdMetric.textContent = state.metric === "messages"
            ? (r.messages != null ? fmtCount(r.messages) : "—")
            : fmtTokens(r.tokens);
          const tdDays = document.createElement("td");
          tdDays.className = "num tabular";
          tdDays.textContent = String(r.activeDays || 0);
          const tdShare = buildShareCell(r.share, r.color);
          tr.appendChild(tdName);
          tr.appendChild(tdMetric);
          tr.appendChild(tdDays);
          tr.appendChild(tdShare);
          tbody.appendChild(tr);
        }
        updateSortIndicators("#agent-table", state.agentSort);
      }

      function renderModelTable() {
        const tbody = document.getElementById("model-tbody");
        if (!tbody) return;
        tbody.textContent = "";
        const rows = sortRows(DATA.models || [], state.modelSort);
        for (const r of rows) {
          const tr = document.createElement("tr");
          const tdModel = document.createElement("td");
          tdModel.textContent = r.model;
          const tdTok = document.createElement("td");
          tdTok.className = "num tabular";
          tdTok.textContent = fmtTokens(r.tokens);
          const tdCache = document.createElement("td");
          tdCache.className = "num tabular";
          tdCache.textContent = fmtTokens(r.cacheRead);
          const tdShare = buildShareCell(r.share, r.color);
          tr.appendChild(tdModel);
          tr.appendChild(tdTok);
          tr.appendChild(tdCache);
          tr.appendChild(tdShare);
          tbody.appendChild(tr);
        }
        updateSortIndicators("#model-table", state.modelSort);
      }

      function buildShareCell(share, color) {
        const td = document.createElement("td");
        td.className = "num tabular";
        const wrap = document.createElement("span");
        wrap.className = "share-cell";
        const track = document.createElement("span");
        track.className = "share-track";
        const fill = document.createElement("span");
        fill.className = "share-fill";
        const pct = Math.max(0, Math.min(100, Math.round((share || 0) * 100)));
        fill.style.width = pct + "%";
        fill.style.background = color || "var(--primary)";
        track.appendChild(fill);
        const txt = document.createElement("span");
        txt.textContent = pct + "%";
        wrap.appendChild(track);
        wrap.appendChild(txt);
        td.appendChild(wrap);
        return td;
      }

      function updateSortIndicators(tableSelector, sortState) {
        document.querySelectorAll(tableSelector + " th.sortable").forEach(th => {
          const ind = th.querySelector(".sort-ind");
          const active = th.dataset.sort === sortState.key;
          if (ind) ind.textContent = active ? (sortState.dir > 0 ? "▲" : "▼") : "";
          th.setAttribute("aria-sort", active ? (sortState.dir > 0 ? "ascending" : "descending") : "none");
        });
      }

      function bindControls() {
        document.querySelectorAll("[data-metric]").forEach(btn => {
          btn.addEventListener("click", () => {
            state.metric = btn.dataset.metric === "messages" ? "messages" : "tokens";
            document.querySelectorAll("[data-metric]").forEach(b => b.classList.toggle("active", b === btn));
            renderAll();
          });
        });

        document.querySelectorAll("[data-group]").forEach(btn => {
          btn.addEventListener("click", () => {
            state.group = btn.dataset.group === "model" ? "model" : "agent";
            document.querySelectorAll("[data-group]").forEach(b => b.classList.toggle("active", b === btn));
            renderAll();
          });
        });

        const themeBtn = document.getElementById("theme-switch");
        if (themeBtn) {
          themeBtn.addEventListener("click", () => {
            const root = document.documentElement;
            const current = root.getAttribute("data-theme")
              || (window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
            root.setAttribute("data-theme", current === "dark" ? "light" : "dark");
          });
        }

        document.querySelectorAll("#agent-table th.sortable").forEach(th => {
          th.addEventListener("click", () => {
            const key = th.dataset.sort;
            if (state.agentSort.key === key) state.agentSort.dir *= -1;
            else { state.agentSort.key = key; state.agentSort.dir = key === "name" ? 1 : -1; }
            renderAgentTable();
          });
        });

        document.querySelectorAll("#model-table th.sortable").forEach(th => {
          th.addEventListener("click", () => {
            const key = th.dataset.sort;
            if (state.modelSort.key === key) state.modelSort.dir *= -1;
            else { state.modelSort.key = key; state.modelSort.dir = key === "model" ? 1 : -1; }
            renderModelTable();
          });
        });
      }

      function renderAll() {
        updateChartTitle();
        renderLegend();
        renderDailyChart();
        renderDrillDown();
        renderAgentTable();
        renderModelTable();
      }

      bindControls();
      renderAll();
    })();
    """
}
