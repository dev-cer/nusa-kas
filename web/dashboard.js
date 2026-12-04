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
    const max = Math.max(1, ...s.series.map(x => x.orders));
    $("bars").innerHTML = s.series.map(x => `<div class="bar"><div class="c">${x.orders ? num(x.orders) : ""}</div>
      <div class="b" style="height:${(x.orders / max) * 150}px"></div><div class="l">${x.minute}</div></div>`).join("");
    $("top").innerHTML = (s.top_outlets || []).map(o => `<tr><td>${esc(o.code)} · ${esc(o.name)}</td><td style="text-align:right">${rp(o.revenue)}</td></tr>`).join("")
      || `<tr><td colspan="2" class="muted">Belum ada transaksi lunas</td></tr>`;
    $("pods").innerHTML = pods.sort((a, b) => a.role.localeCompare(b.role) || a.name.localeCompare(b.name)).map(p =>
      `<div class="pod"><span class="r ${p.role}">${p.role}</span><code>${esc(p.name)}</code><span class="muted">${num(p.requests)} req</span></div>`).join("")
      || `<span class="muted">Menunggu heartbeat pod…</span>`;
    $("recent").innerHTML = (s.recent || []).map(o => `<tr><td>${esc(o.time)}</td><td><code>${esc(o.id)}</code></td><td>${esc(o.outlet)}</td>
      <td>${o.method === "qris" ? "QRIS (sim)" : "Tunai"}</td><td><code>${esc(o.pod)}</code></td><td style="text-align:right">${rp(o.total)}</td></tr>`).join("")
      || `<tr><td colspan="6" class="muted">Belum ada transaksi</td></tr>`;
  } catch (e) { $("served").textContent = "gagal memuat: " + e.message; }
}
tick(); setInterval(tick, 2000);
