// Simulasi "jam makan siang": ratusan outlet melakukan checkout bersamaan.
// Profil: PROFILE=smoke | quick (±3 menit, untuk rekaman) | lunch (default) | peak
// Jalankan lokal:  k6 run -e BASE_URL=http://<IP-LB> k6/lunch-rush.js
// Jalankan di cluster: kubectl apply -k k6   (lihat README)
import http from "k6/http";
import { check, sleep } from "k6";

const BASE = __ENV.BASE_URL || "http://nusakas-api.nusakas.svc.cluster.local";
const PROFILE = __ENV.PROFILE || "lunch";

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
  scenarios: { lunch_rush: { executor: "ramping-vus", startVUs: 0, stages: profiles[PROFILE] || profiles.lunch, gracefulRampDown: "10s" } },
  thresholds: { http_req_failed: ["rate<0.01"], "http_req_duration{name:checkout}": ["p(95)<1000"] },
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
  if (ok && method === "qris") {
    sleep(0.5 + Math.random()); // pelanggan scan QR
    const id = res.json("order_id");
    const wh = http.post(`${BASE}/api/payments/webhook`, JSON.stringify({ order_id: id, status: "PAID" }), params("webhook"));
    check(wh, { "webhook 202": (r) => r.status === 202 });
  }
  sleep(1 + Math.random() * 2); // jeda antar transaksi di satu outlet
}
