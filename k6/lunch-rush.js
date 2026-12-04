// Simulasi "jam makan siang": ratusan outlet melakukan checkout bersamaan.
// Profil: PROFILE=smoke | quick (default, ±3 menit) | lunch (±7 menit) | peak
// Jalankan lokal:  k6 run -e BASE_URL=http://<IP-LB> k6/lunch-rush.js
// Jalankan di cluster: kubectl apply -k k6   (lihat README)
import http from "k6/http";
import { check, sleep } from "k6";

const BASE = __ENV.BASE_URL || "http://nusakas-api.nusakas.svc.cluster.local";
const PROFILE = __ENV.PROFILE || "quick";

const profiles = {
  smoke: [{ duration: "30s", target: 10 }],
  quick: [
    { duration: "30s", target: 120 },
    { duration: "30s", target: 250 },
    { duration: "90s", target: 250 },
    { duration: "20s", target: 0 },
  ],
  lunch: [
    { duration: "1m", target: 100 },  // outlet mulai ramai
    { duration: "2m", target: 250 },  // jam 12.00
    { duration: "3m", target: 250 },  // puncak bertahan
    { duration: "1m", target: 0 },    // reda
  ],
  peak: [
    { duration: "1m", target: 200 },
    { duration: "3m", target: 400 },
    { duration: "1m", target: 0 },
  ],
};

export const options = {
  scenarios: { lunch_rush: { executor: "ramping-vus", startVUs: 0, stages: profiles[PROFILE] || profiles.quick, gracefulRampDown: "10s" } },
  thresholds: { "http_req_failed{name:checkout}": ["rate<0.01"], "http_req_duration{name:checkout}": ["p(95)<1000"], "http_reqs{name:checkout}": ["count>=0"] },
  summaryTrendStats: ["avg", "p(90)", "p(95)", "max"],
};

const items = ["kopi-aren", "americano", "matcha", "teh-manis", "jeruk", "air", "nasgor", "mie-ayam", "geprek", "soto", "roti-bakar", "pisgor"];
const headers = { "Content-Type": "application/json" };
const params = (name) => ({ headers, timeout: "5s", tags: { name } });

export default function () {
  if (Math.random() < 0.2) {
    http.get(`${BASE}/api/menu`, params("menu"));
  }
  const outlet = "NK-" + String(1 + Math.floor(Math.random() * 500)).padStart(3, "0");
  const n = 1 + Math.floor(Math.random() * 3);
  const cart = Array.from({ length: n }, () => ({ id: items[Math.floor(Math.random() * items.length)], qty: 1 + Math.floor(Math.random() * 2) }));
  const method = Math.random() < 0.65 ? "qris" : "cash";
  const res = http.post(`${BASE}/api/checkout`, JSON.stringify({ outlet, method, items: cart }), params("checkout"));
  const ok = check(res, { "checkout 201": (r) => r.status === 201 });
  if (!ok) {
    // Seperti aplikasi kasir sungguhan: laporkan transaksi gagal ke server (telemetri sisi klien).
    const reason = res.status === 0 ? "timeout" : "http_" + res.status;
    http.post(`${BASE}/api/events`, JSON.stringify({ type: "checkout_failed", reason }), { headers, timeout: "15s", tags: { name: "event" } });
  }
  if (ok && method === "qris") {
    sleep(0.5 + Math.random()); // pelanggan scan QR
    const id = res.json("order_id");
    const wh = http.post(`${BASE}/api/payments/webhook`, JSON.stringify({ order_id: id, status: "PAID" }), params("webhook"));
    check(wh, { "webhook 202": (r) => r.status === 202 });
  }
  sleep(1 + Math.random() * 2); // jeda antar transaksi di satu outlet
}

// Ringkasan ringkas + baris mesin (NUSAKAS_SUMMARY) yang dibaca scripts/demo.sh.
export function handleSummary(data) {
  const m = data.metrics;
  const val = (name, key) => (m[name] && m[name].values ? m[name].values[key] : undefined);
  const reqs = val("http_reqs", "count") || 0;
  const rps = val("http_reqs", "rate") || 0;
  // Transaksi gagal = checkout yang tidak berhasil (timeout/error), sama dengan yang terlihat di dashboard.
  const failedRate = val("http_req_failed{name:checkout}", "rate") ?? val("http_req_failed", "rate") ?? 0;
  const failed = val("http_req_failed{name:checkout}", "passes") ?? val("http_req_failed", "passes") ?? 0; // "passes" = gagal
  const checkouts = val("http_reqs{name:checkout}", "count") ?? 0;
  const p95 = val("http_req_duration{name:checkout}", "p(95)") ?? val("http_req_duration", "p(95)") ?? 0;
  const avg = val("http_req_duration{name:checkout}", "avg") ?? 0;
  const checks = val("checks", "rate") ?? 0;
  const iters = val("iterations", "count") || 0;
  const vusMax = val("vus_max", "max") || 0;
  let thresholdsOk = true;
  for (const k in m) {
    if (m[k].thresholds) for (const t in m[k].thresholds) if (!m[k].thresholds[t].ok) thresholdsOk = false;
  }
  const s = {
    profile: PROFILE, reqs, rps: +rps.toFixed(1), p95_ms: Math.round(p95), avg_ms: Math.round(avg),
    failed, failed_pct: +(failedRate * 100).toFixed(2), checkouts, checks_pct: +(checks * 100).toFixed(2),
    iterations: iters, vus_max: vusMax, thresholds_ok: thresholdsOk,
  };
  const txt = [
    "",
    `NusaKas lunch-rush · profil ${PROFILE}`,
    `  outlet (VU) puncak : ${vusMax}`,
    `  request total      : ${reqs} (${s.rps}/s)`,
    `  checkout p95       : ${s.p95_ms} ms (rata-rata ${s.avg_ms} ms)`,
    `  checkout gagal     : ${s.failed_pct}% (${failed} dari ${checkouts} checkout)`,
    `  checks sukses      : ${s.checks_pct}%`,
    `  threshold          : ${thresholdsOk ? "LULUS" : "GAGAL"} (gagal < 1%, p95 checkout < 1000 ms)`,
    `NUSAKAS_SUMMARY ${JSON.stringify(s)}`,
    "",
  ].join("\n");
  return { stdout: txt };
}
