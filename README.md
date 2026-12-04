# NusaKas · Demo POS SaaS di Civo Kubernetes

> **NusaKas adalah aplikasi demo.** Semua outlet, transaksi, dan pembayaran QRIS adalah **simulasi**. Tidak ada gateway pembayaran sungguhan. Jangan tampilkan NusaKas sebagai pelanggan Civo.

NusaKas mensimulasikan platform POS (aplikasi kasir) multi-tenant milik vendor POS lokal: **500 outlet**, kasir web, dashboard owner real-time, callback pembayaran QRIS (simulasi), dan worker pemroses antrean. Aplikasi ini dipakai untuk video *"Jam Makan Siang, 500 Outlet, 0 Transaksi Gagal: POS di Civo Kubernetes"*.

Yang ditunjukkan: backend POS yang kewalahan di jam sibuk (**before**), lalu siap menghadapi lonjakan di Civo Kubernetes region Jakarta (**after**) dengan HPA, PDB, antrean, dan penambahan node pool.

## Alur cepat (dari git clone sampai demo)

```bash
# 1. Ambil kode
git clone https://github.com/dev-cer/nusa-kas.git
cd nusa-kas

# 2. Buat cluster di portal Civo (Kubernetes → Create cluster, region JKT1, 3 node Medium),
#    unduh kubeconfig dari halaman cluster, lalu:
export KUBECONFIG=~/Downloads/civo-nusakas-demo-kubeconfig     # Windows PowerShell: $env:KUBECONFIG="$HOME\Downloads\civo-nusakas-demo-kubeconfig"
kubectl get nodes

# 3. BEFORE: deploy versi belum siap jam sibuk
kubectl apply -k k8s/overlays/before
kubectl -n nusakas get svc nusakas-api -w        # tunggu EXTERNAL-IP, buka http://<IP>/ dan /dashboard

# 4. Load test jam makan siang (catat angka ringkasan k6)
kubectl apply -k k6
kubectl -n nusakas logs -f job/nusakas-lunch-rush

# 5. AFTER: versi siap jam sibuk, lalu uji ulang
kubectl -n nusakas delete job nusakas-lunch-rush
kubectl apply -k k8s/overlays/after
kubectl apply -k k6
kubectl -n nusakas get hpa -w                     # replika naik; di portal tambah node pool 3 → 5

# 6. Bersih-bersih
kubectl delete namespace nusakas                  # lalu hapus cluster dari portal Civo
```

Yang dibutuhkan di laptop hanya `git` dan `kubectl` (v1.21+ sudah termasuk `-k`/kustomize). Tidak perlu Docker atau Go, karena image sudah tersedia di `ghcr.io/dev-cer/nusa-kas:latest` (pastikan package sudah **Public**, lihat langkah 0).

## Rekam bagian terminal dengan asciinema

Bagian UI (portal Civo, kasir, dashboard) direkam dengan screen recorder biasa. Bagian terminal direkam dengan `scripts/demo.sh`, yang mengetik perintah dengan efek ketik dan memberi komentar di tiap langkah. asciinema tidak berjalan native di Windows, jadi pakai **WSL (Ubuntu)**.

**Persiapan WSL (sekali saja):**
```bash
sudo apt update && sudo apt install -y asciinema git curl
curl -LO "https://dl.k8s.io/release/$(curl -Ls https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
sudo install -m 0755 kubectl /usr/local/bin/kubectl && rm kubectl
cd /mnt/c/Users/<USER>/Documents/nusa-kas && git pull
```

**Urutan take (UI ↔ terminal):**

| # | Rekam di | Aksi |
|---|---|---|
| 1 | UI | Portal Civo → buat cluster `nusa-kas` (JKT1) sampai Active → **Download kubeconfig** |
| 2 | Terminal | `asciinema rec -i 2 --overwrite casts/01-start.cast -c "bash scripts/demo.sh start"`: kubeconfig → `git clone` → deploy BEFORE → URL akses |
| 3 | UI | Buka kasir dan dashboard; portal → **Load Balancers** (blur IP di editor video atau pakai F11 untuk menyembunyikan address bar) |
| 4 | Terminal + UI | `asciinema rec -i 2 --overwrite casts/02-load-before.cast -c "bash scripts/demo.sh load"`; sambil berjalan, rekam dashboard (1 pod API, transaksi tersendat) |
| 5 | Terminal | `asciinema rec -i 2 --overwrite casts/03-after.cast -c "bash scripts/demo.sh after"` |
| 6 | Terminal + UI | `asciinema rec -i 2 --overwrite casts/04-load-after.cast -c "bash scripts/demo.sh load"`; saat muncul *Pod Pending*, rekam portal → **Node pools** → tambah node; rekam dashboard saat pod bertambah |
| 7 | Terminal | Take ulang dari awal: `bash scripts/demo.sh reset` |

**Penyamaran IP:** secara default (`MASK_IP=1`) semua alamat IPv4 di output terminal diganti `xxx.xxx.xxx.xxx`, termasuk node, pod, service, external IP LoadBalancer, dan URL akses. Penyamaran ini tidak berlaku untuk browser, jadi IP di address bar perlu di-blur saat editing atau disembunyikan dengan mode layar penuh (F11). Untuk latihan tanpa penyamaran: `MASK_IP=0 bash scripts/demo.sh start`.

**Clone:** `start` dan `clone` meng-clone ulang repo ke `~/nusakas-demo/nusa-kas` (folder di-reset setiap kali), lalu deploy dari folder hasil clone tersebut. Segmen berikutnya (`load`, `after`) otomatis bekerja di folder itu.

Catatan:
- `connect` otomatis mengambil file `*kubeconfig*` terbaru dari folder Downloads Windows, menyalinnya ke `~/.kube/nusa-kas.yaml`, lalu menolak file yang kosong (tanpa context). Path lain: `KUBECONFIG_SRC=/mnt/c/.../file bash scripts/demo.sh connect`.
- Profil k6 default untuk rekaman adalah `quick` (±3 menit). Untuk demo panjang: `PROFILE=lunch bash scripts/demo.sh load`.
- Tempo: `TYPE_SPEED=0.04 PAUSE=2` untuk lebih lambat. `-i 2` memangkas jeda diam lebih dari 2 detik di rekaman.
- Putar ulang: `asciinema play casts/02-before.cast`. Jadikan GIF/video untuk editing dengan [agg](https://github.com/asciinema/agg): `agg casts/02-before.cast 02-before.gif`.
- File `.cast` berisi semua output terminal. Skrip tidak mencetak isi kubeconfig, tetapi tetap periksa sebelum dibagikan.

## Arsitektur

```
 Tablet kasir (web) ──▶ LoadBalancer Civo ──▶ nusakas-api (Deployment + HPA 3–12)
 Dashboard owner  ──▶        │                       │  checkout, stats, webhook
 Callback QRIS (simulasi) ───┘                       ▼
                                                  Redis  ◀── nusakas-worker (HPA 2–6)
                                    (antrean pembayaran, statistik, heartbeat pod)
```

| Komponen | Isi |
|---|---|
| `nusakas-api` | Go, satu binary (`MODE=api`). Menyajikan kasir web `/`, dashboard `/dashboard`, dan REST API |
| `nusakas-worker` | Binary yang sama (`MODE=worker`). Memproses antrean callback QRIS dan struk |
| `redis` | Antrean + statistik bersama, tanpa persistensi (demo) |
| `k6/` | Load test "lunch-rush" (bisa dijalankan dari dalam cluster) |

Endpoint API: `GET /api/menu`, `POST /api/checkout`, `POST /api/payments/webhook`, `GET /api/orders/{id}`, `GET /api/stats`, `GET /api/info`, `/healthz`, `/readyz`. Setiap respons membawa header `X-Served-By` berisi nama pod.

## Struktur repo

```
main.go, store.go, resp.go   # aplikasi (tanpa dependensi eksternal)
web/                         # kasir & dashboard (HTML/CSS/JS, di-embed ke binary)
k8s/base/                    # namespace, redis, api, worker, service LoadBalancer
k8s/overlays/before/         # 1 replika, CPU limit 100m, tanpa HPA (kondisi "lemot")
k8s/overlays/after/          # right-sized, HPA, PDB, topology spread, rolling update tanpa downtime
k6/                          # lunch-rush.js + Job in-cluster
.github/workflows/image.yml  # build & push image ke ghcr.io/dev-cer/nusa-kas
```

## 0. Persiapan image (sekali saja)

1. Setiap push ke `main` membuat GitHub Actions membangun image `ghcr.io/dev-cer/nusa-kas:latest` (amd64 + arm64).
2. **Jadikan package publik**, supaya cluster bisa menarik image tanpa secret: GitHub → profil/org `dev-cer` → **Packages** → `nusa-kas` → **Package settings** → **Change visibility → Public**.
   Kalau langkah ini terlewat, pod akan `ImagePullBackOff` (403 dari GHCR).

## 1. Coba lokal (opsional)

```bash
go run .                 # mode memori, buka http://localhost:8080 dan /dashboard
# atau dengan Redis:
docker run -d -p 6379:6379 redis:7-alpine
REDIS_ADDR=localhost:6379 MODE=api go run . &
REDIS_ADDR=localhost:6379 MODE=worker PORT=8081 go run .
```

## 2. Buat cluster dari Civo portal (bagian yang direkam)

1. Login ke dashboard Civo → **Kubernetes** → **Create new cluster**.
2. Isi:
   - Name: `nusakas-demo`
   - Region: **Jakarta (JKT1)**
   - Node pool: 3 node, ukuran **Medium** (2 vCPU / 4 GB) atau sesuai kuota
   - Network & firewall: default (pastikan port 80 dan 6443 terbuka)
   - Marketplace apps: tidak wajib
3. Klik **Create** dan rekam timer sampai status cluster **Active**. Cluster siap di bawah 90 detik adalah klaim Civo. Pakai angka dari rekaman Anda sendiri.
4. Unduh **kubeconfig** dari halaman cluster, lalu:
   ```bash
   export KUBECONFIG=~/Downloads/civo-nusakas-demo-kubeconfig
   kubectl get nodes
   kubectl top nodes   # memastikan metrics-server aktif (dibutuhkan HPA)
   ```
   Kalau `kubectl top` belum berjalan, tunggu 1–2 menit. Kalau masih belum, pasang metrics-server dari Marketplace Civo.

CLI alternatif:
```bash
civo kubernetes create nusakas-demo --region JKT1 --nodes 3 --size g4s.kube.medium --wait --save --merge --switch
```

## 3. Skenario demo

### Before: belum siap jam sibuk
```bash
kubectl apply -k k8s/overlays/before
kubectl -n nusakas get pods,svc -w      # tunggu EXTERNAL-IP pada nusakas-api
```
- Buka `http://<EXTERNAL-IP>/` (kasir) dan `http://<EXTERNAL-IP>/dashboard` (owner).
- Di portal Civo, menu **Load Balancers** menampilkan LB yang dibuat otomatis oleh Service. Bagus untuk direkam.

Jalankan load test jam makan siang (dari dalam cluster, region JKT1):
```bash
kubectl apply -k k6
kubectl -n nusakas logs -f job/nusakas-lunch-rush
```
Hasil yang diharapkan: p95 checkout tinggi, banyak request gagal/timeout, `kubectl -n nusakas top pods` menunjukkan API mentok di 100m (CPU throttling). Di dashboard terlihat hanya 1 pod API. **Catat angka ringkasan k6 untuk video.**

### After: siap jam sibuk di Civo
```bash
kubectl -n nusakas delete job nusakas-lunch-rush --ignore-not-found
kubectl apply -k k8s/overlays/after
kubectl -n nusakas get hpa,pdb
kubectl apply -k k6
```
Sambil k6 berjalan, rekam:
- `kubectl -n nusakas get hpa -w` (replika API naik 3 → 12)
- Dashboard NusaKas: kartu **Pod aktif** bertambah dan chip pod baru muncul, transaksi/menit naik, antrean pembayaran tetap rendah
- Portal Civo → cluster → **Node pools**: ubah jumlah node 3 → 5 saat pod mulai `Pending`, lalu rekam node baru masuk

Hasil yang diharapkan: request gagal ≈ 0 dan p95 jauh lebih rendah. Gunakan angka dari ringkasan k6 Anda sendiri.

### Rolling update tanpa downtime (opsional)
```bash
kubectl -n nusakas rollout restart deploy/nusakas-api
kubectl -n nusakas rollout status deploy/nusakas-api
```
Kasir tetap bisa checkout selama rollout berkat `maxUnavailable: 0`, readiness probe, graceful shutdown, dan PDB.

### Profil k6
| Profil | VU puncak | Durasi | Kegunaan |
|---|---|---|---|
| `smoke` | 10 | 30 dtk | Cek cepat setelah deploy |
| `lunch` (default) | 250 | ±7 menit | Demo utama |
| `peak` | 400 | ±5 menit | Memicu penambahan node |

Ganti profil: edit `PROFILE` di `k6/job.yaml`, atau jalankan dari laptop:
`k6 run -e BASE_URL=http://<EXTERNAL-IP> -e PROFILE=smoke k6/lunch-rush.js`

## 4. Konfigurasi (env)

| Env | Default | Fungsi |
|---|---|---|
| `MODE` | `all` | `api`, `worker`, atau `all` (lokal) |
| `REDIS_ADDR` | kosong | Kosong = penyimpanan memori (hanya untuk satu proses) |
| `CHECKOUT_CPU_MS` | `15` | Simulasi beban logika bisnis per checkout (memicu HPA) |
| `WORKER_CPU_MS` | `10` | Beban per pembayaran/struk di worker |
| `REGION`, `CLUSTER_NAME` | `JKT1`, `lokal` | Label yang tampil di UI |
| `SHUTDOWN_DELAY_SEC` | `5` | Jeda sebelum shutdown agar endpoint dilepas dulu |

## 5. Bersih-bersih

```bash
kubectl delete namespace nusakas   # sekaligus menghapus LoadBalancer
civo kubernetes delete nusakas-demo --region JKT1
```
Atau hapus cluster dari portal Civo. **Jangan lupa**, supaya kredit tidak terus terpakai.

## 6. Batas klaim untuk konten

- Selalu beri label "NusaKas: aplikasi demo, data simulasi".
- Angka before/after hanya dari output k6 sungguhan di JKT1. Simpan buktinya (`--summary-export`).
- "Cluster < 90 detik" disebut sebagai klaim Civo. "Hemat hingga 65% vs AWS" selalu disertai skenario standar Civo dan harga list Januari 2026.
- Jangan pakai logo bank, penyedia QRIS, atau aplikasi POS sungguhan.

---
PT Arupa Cloud Nusantara · Civo Indonesia · sales.id@civo.com · civo.com/indonesia
