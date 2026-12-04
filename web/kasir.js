const rp = n => "Rp" + Math.round(n).toLocaleString("id-ID");
const $ = id => document.getElementById(id);
let menu = [], cart = {}, cat = "Semua", current = null;

async function api(path, opts = {}) {
  const ctl = new AbortController(), t = setTimeout(() => ctl.abort(), 8000); // batas tunggu kasir 8 detik
  let r;
  try { r = await fetch(path, { ...opts, signal: ctl.signal }); }
  catch (e) { throw new Error(e.name === "AbortError" ? "timeout: server terlalu lama merespons" : "jaringan bermasalah"); }
  finally { clearTimeout(t); }
  const pod = r.headers.get("X-Served-By"); if (pod) $("pod").textContent = pod;
  const body = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(body.error || ("HTTP " + r.status));
  return body;
}

async function init() {
  const info = await api("/api/info"); $("region").textContent = info.region;
  const m = await api("/api/menu"); menu = m.items;
  $("outlet").innerHTML = m.outlets.map(o => `<option value="${o.code}">${o.code} · ${o.name}</option>`).join("");
  const cats = ["Semua", ...new Set(menu.map(i => i.cat))];
  $("chips").innerHTML = cats.map(c => `<button class="chip${c === cat ? " active" : ""}" data-c="${c}">${c}</button>`).join("");
  $("chips").onclick = e => { if (e.target.dataset.c) { cat = e.target.dataset.c; init.renderChips(); render(); } };
  init.renderChips = () => [...$("chips").children].forEach(b => b.classList.toggle("active", b.dataset.c === cat));
  render();
}

function render() {
  $("grid").innerHTML = menu.filter(i => cat === "Semua" || i.cat === cat).map(i => `
    <button class="item" data-id="${i.id}">${cart[i.id] ? `<span class="q">${cart[i.id]}</span>` : ""}
      <div class="ic">${i.icon}</div><div class="nm">${i.name}</div><div class="pr">${rp(i.price)}</div></button>`).join("");
  const ids = Object.keys(cart);
  $("lines").innerHTML = ids.length ? ids.map(id => {
    const it = menu.find(m => m.id === id);
    return `<div class="line"><div class="n">${it.name}<div class="s">${rp(it.price)}</div></div>
      <div class="qty"><button data-d="-1" data-id="${id}">−</button><b>${cart[id]}</b><button data-d="1" data-id="${id}">+</button></div></div>`;
  }).join("") : `<div class="empty">Pilih menu untuk mulai transaksi</div>`;
  const sub = ids.reduce((s, id) => s + menu.find(m => m.id === id).price * cart[id], 0);
  const tax = Math.floor(sub * 11 / 100);
  $("sub").textContent = rp(sub); $("tax").textContent = rp(tax); $("tot").textContent = rp(sub + tax);
  $("cash").disabled = $("qris").disabled = !ids.length;
}

$("grid").onclick = e => { const b = e.target.closest(".item"); if (b) { cart[b.dataset.id] = (cart[b.dataset.id] || 0) + 1; render(); } };
$("lines").onclick = e => {
  const b = e.target.closest("button[data-d]"); if (!b) return;
  const id = b.dataset.id; cart[id] += +b.dataset.d; if (cart[id] <= 0) delete cart[id]; render();
};

async function checkout(method) {
  const items = Object.entries(cart).map(([id, qty]) => ({ id, qty }));
  $("cash").disabled = $("qris").disabled = true;
  try {
    current = await api("/api/checkout", { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ outlet: $("outlet").value, method, items }) });
    if (method === "cash") return showReceipt(current, "Tunai");
    $("q-order").textContent = `Order ${current.order_id} · ${current.outlet_name}`;
    $("q-total").textContent = rp(current.total);
    $("q-status").className = "status wait"; $("q-status").textContent = "Menunggu pembayaran…";
    $("q-paid").disabled = false;
    drawQR(current.qris_payload); $("m-qris").classList.add("show");
  } catch (e) {
    // Laporkan transaksi gagal ke server (telemetri), lalu beri tahu kasir.
    fetch("/api/events", { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ type: "checkout_failed", reason: e.message }) }).catch(() => {});
    alert("Checkout gagal: " + e.message); render();
  }
}
$("cash").onclick = () => checkout("cash");
$("qris").onclick = () => checkout("qris");
$("q-cancel").onclick = () => { $("m-qris").classList.remove("show"); render(); };

// Simulasi callback dari penyedia QRIS -> webhook -> antrean -> worker
$("q-paid").onclick = async () => {
  $("q-paid").disabled = true;
  $("q-status").textContent = "Callback QRIS (simulasi) dikirim, diproses worker…";
  try {
    await api("/api/payments/webhook", { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ order_id: current.order_id, status: "PAID" }) });
    for (let i = 0; i < 40; i++) {
      await new Promise(r => setTimeout(r, 400));
      const o = await api("/api/orders/" + current.order_id);
      if (o.status === "PAID") { $("m-qris").classList.remove("show"); return showReceipt(current, "QRIS (simulasi)", o.paid_by); }
    }
    throw new Error("worker belum memproses pembayaran");
  } catch (e) { $("q-status").className = "status err"; $("q-status").textContent = e.message; $("q-paid").disabled = false; }
};

function showReceipt(o, method, worker) {
  $("receipt").innerHTML = `<div style="text-align:center"><b>${o.outlet_name}</b><br>${new Date().toLocaleString("id-ID")}</div><hr>
    ${o.lines.map(l => `<div class="r"><span>${l.qty}× ${l.name}</span><span>${rp(l.qty * l.price)}</span></div>`).join("")}<hr>
    <div class="r"><span>Subtotal</span><span>${rp(o.subtotal)}</span></div><div class="r"><span>PPN 11%</span><span>${rp(o.tax)}</span></div>
    <div class="r"><b>TOTAL</b><b>${rp(o.total)}</b></div><div class="r"><span>Bayar</span><span>${method}</span></div><hr>
    <div style="font-size:11px;color:#64748b">Order ${o.order_id}<br>API pod: ${o.served_by}${worker ? `<br>Worker pod: ${worker}` : ""}<br>Struk demo · data simulasi</div>`;
  $("m-receipt").classList.add("show");
}
$("r-close").onclick = () => { $("m-receipt").classList.remove("show"); cart = {}; render(); };

// Pola mirip QR yang digambar dari hash payload (hanya ilustrasi, bukan QR yang bisa dibayar).
function drawQR(text) {
  const c = $("qr"), x = c.getContext("2d"), n = 29, s = c.width / n;
  let h = 2166136261; const rnd = () => { h ^= h << 13; h ^= h >>> 17; h ^= h << 5; return (h >>> 0) / 4294967296; };
  for (const ch of text) h = Math.imul(h ^ ch.charCodeAt(0), 16777619);
  x.fillStyle = "#fff"; x.fillRect(0, 0, c.width, c.height); x.fillStyle = "#0b2545";
  const finder = (cx, cy) => { x.fillRect(cx * s, cy * s, 7 * s, 7 * s); x.fillStyle = "#fff"; x.fillRect((cx + 1) * s, (cy + 1) * s, 5 * s, 5 * s);
    x.fillStyle = "#0b2545"; x.fillRect((cx + 2) * s, (cy + 2) * s, 3 * s, 3 * s); };
  for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) {
    const inF = (i < 8 && j < 8) || (i > n - 9 && j < 8) || (i < 8 && j > n - 9);
    if (!inF && rnd() > 0.52) x.fillRect(i * s, j * s, s, s);
  }
  finder(0, 0); finder(n - 7, 0); finder(0, n - 7);
}
init().catch(e => { $("grid").innerHTML = `<div class="empty">Gagal memuat: ${e.message}</div>`; });
