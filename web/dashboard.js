const rp = n => "Rp" + Math.round(n).toLocaleString("id-ID");
const num = n => Math.round(n).toLocaleString("id-ID");
const $ = id => document.getElementById(id);
const esc = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

async function tick() {
  try {
    const r = await fetch("/api/stats", { cache: "no-store" });
    const s = await r.json();
    $("region").textContent = s.region; $("cluster").textContent = s.cluster; $("served").textContent = s.served_by;
    const last = s.series[s.series.length - 1] || { orders: 0 }, prev = s.series[s.series.length - 2] || { orders: 0 };
    $("tpm").textContent = num(Math.max(last.orders, prev.orders));
    $("tpmh").textContent = `menit ini ${num(last.orders)} · menit lalu ${num(prev.orders)}`;
    $("rev").textContent = rp(s.revenue_total); $("paid").textContent = num(s.paid_total) + " transaksi lunas";
    $("orders").textContent = num(s.orders_total); $("outlets").textContent = s.outlet_count + " outlet tersimulasi";
    $("queue").textContent = num(s.queue_payments); $("jobs").textContent = num(s.queue_jobs) + " struk menunggu";
    const pods = s.pods || [], api = pods.filter(p => p.role === "api").length;
    $("podcount").textContent = pods.length; $("podsplit").textContent = `api ${api} · worker ${pods.length - api}`;
    // Status transaksi: sukses (termasuk lambat), lambat, gagal
    const okT = s.ok_total || 0, slowT = s.slow_total || 0, failT = s.failed_total || 0, all = okT + failT;
    const pct = v => all ? (v * 100 / all) : 0, fmtp = v => v.toLocaleString("id-ID", { maximumFractionDigits: 1 }) + "%";
    $("okc").textContent = num(okT); $("okp").textContent = all ? fmtp(pct(okT)) + " dari semua checkout" : "–";
    $("slowc").textContent = num(slowT); $("slowp").textContent = all ? fmtp(pct(slowT)) + " · pelanggan menunggu lama" : "pelanggan menunggu lama";
    $("failc").textContent = num(failT); $("failp").textContent = all ? fmtp(pct(failT)) + " · timeout / error" : "timeout / error";
    $("rate").textContent = all ? fmtp(pct(okT - slowT)) : "–";
    $("rate").title = "checkout sukses dan cepat (≤ 2 detik)";
    $("rate-ok").style.width = pct(okT - slowT) + "%"; $("rate-slow").style.width = pct(slowT) + "%"; $("rate-bad").style.width = pct(failT) + "%";

    const tot = x => (x.ok || 0) + (x.failed || 0);
    const max = Math.max(1, ...s.series.map(tot));
    $("bars").innerHTML = s.series.map(x => {
      const fast = Math.max(0, (x.ok || 0) - (x.slow || 0)), h = v => (v / max) * 150;
      return `<div class="bar"><div class="c">${tot(x) ? num(tot(x)) : ""}</div>
        <div class="stack" style="height:${h(tot(x))}px"><div class="s-ok" style="height:${h(fast)}px"></div>
        <div class="s-slow" style="height:${h(x.slow || 0)}px"></div><div class="s-bad" style="height:${h(x.failed || 0)}px"></div></div>
        <div class="l">${x.minute}</div></div>`;
    }).join("");
    $("top").innerHTML = (s.top_outlets || []).map(o => `<tr><td>${esc(o.code)} · ${esc(o.name)}</td><td style="text-align:right">${rp(o.revenue)}</td></tr>`).join("")
      || `<tr><td colspan="2" class="muted">Belum ada transaksi lunas</td></tr>`;
    $("pods").innerHTML = pods.sort((a, b) => a.role.localeCompare(b.role) || a.name.localeCompare(b.name)).map(p =>
      `<div class="pod"><span class="r ${p.role}">${p.role}</span><code>${esc(p.name)}</code><span class="muted">${num(p.requests)} req</span></div>`).join("")
      || `<span class="muted">Menunggu heartbeat pod…</span>`;
    $("recent").innerHTML = (s.recent || []).map(o => `<tr><td>${esc(o.time)}</td><td><code>${esc(o.id)}</code></td><td>${esc(o.outlet)}</td>
      <td>${o.method === "qris" ? "QRIS (sim)" : "Tunai"}</td><td><code>${esc(o.pod)}</code></td>
      <td style="text-align:right" class="${o.ms > 2000 ? "ms-slow" : "ms-ok"}">${o.ms != null ? (o.ms >= 1000 ? (o.ms / 1000).toLocaleString("id-ID", { maximumFractionDigits: 1 }) + " dtk" : o.ms + " ms") : "–"}</td>
      <td style="text-align:right">${rp(o.total)}</td></tr>`).join("")
      || `<tr><td colspan="7" class="muted">Belum ada transaksi</td></tr>`;
  } catch (e) { $("served").textContent = "gagal memuat: " + e.message; }
}
tick(); setInterval(tick, 2000);
