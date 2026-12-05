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

# 4. Load test jam sibuk 5 → 30 → 90 transaksi/detik (catat angka ringkasan k6)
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

## Rekam video (terminal + UI)

Bagian UI (portal Civo, kasir, dashboard) direkam dengan screen recorder biasa. Bagian terminal direkam dengan `scripts/demo.sh` lewat asciinema di **WSL (Ubuntu)**. Secara default skrip memakai **mode awam** (`AWAM=1`): banner "LANGKAH x dari 7", kalimat "✓ Artinya: …", panel pemantauan sederhana, kotak hasil, dan perbandingan SEBELUM vs SESUDAH. Untuk audiens DevOps, pakai `AWAM=0`.

**Persiapan WSL (sekali saja):** dari PowerShell `git pull`, lalu `wsl -d Ubuntu`, lalu:
```bash
cd /mnt/c/Users/<USER>/Documents/nusa-kas
bash scripts/setup-wsl.sh
```

**Agar alamat terlihat nyata di browser (opsional, disarankan):** buat A record, misalnya `nusakas-demo.arupacloud.com` → IP LoadBalancer (lihat dengan `bash scripts/demo.sh url`), lalu jalankan semua segmen dengan `DEMO_HOST=nusakas-demo.arupacloud.com`. Terminal dan browser akan menampilkan nama domain, bukan IP, sehingga tidak perlu blur.

**Urutan take (UI ↔ terminal):**

| # | Rekam di | Aksi |
|---|---|---|
| 1 | UI | Portal Civo → buat cluster `nusa-kas` (JKT1) sampai Active → **Download kubeconfig** |
| 2 | Terminal | `asciinema rec -i 2 --overwrite casts/01-start.cast -c "bash scripts/demo.sh start"`: Langkah 1–4 (kubeconfig → `git clone` → pasang aplikasi → alamat akses) |
| – | *Jangan direkam* | `bash scripts/demo.sh url`: menampilkan alamat asli dan membuka kasir + dashboard di browser Windows |
| 3 | UI | Browser: kasir (buat 1–2 transaksi, termasuk "QRIS simulasi") dan dashboard; portal → **Load Balancers**. Tekan F11 kalau tidak memakai `DEMO_HOST` |
| 4 | Terminal + UI | `asciinema rec -i 2 --overwrite casts/02-load-before.cast -c "bash scripts/demo.sh load"`: Langkah 5. Sambil berjalan, rekam dashboard: 1 kasir, antrean pembayaran menumpuk |
| 5 | Terminal | `asciinema rec -i 2 --overwrite casts/03-after.cast -c "bash scripts/demo.sh after"`: Langkah 6 |
| – | *Jangan direkam* | `bash scripts/demo.sh clear`: mengosongkan data dashboard (restart Redis) supaya angka SESUDAH terlihat bersih. Aplikasi tetap jalan |
| 6 | Terminal + UI | `asciinema rec -i 2 --overwrite casts/04-load-after.cast -c "bash scripts/demo.sh load"`: Langkah 7. Saat muncul **"Server penuh"**, rekam portal → **Node pools** → tambah node; rekam dashboard saat kartu "Pod aktif" bertambah. Di akhir tampil kotak **SEBELUM vs SESUDAH** |
| 7 | – | Take ulang: `bash scripts/demo.sh reset`, lalu mulai lagi dari #2. Sebelum take #2, jalankan juga `clear` kalau namespace masih ada, agar dashboard mulai dari nol |

Catatan:
- **Penyamaran IP** (`MASK_IP=1`, default): setiap digit IP diganti `x` dengan panjang yang sama, sehingga kolom tabel tetap rata. URL akses ditampilkan sebagai `xxx.xxx.xxx.xxx` atau `DEMO_HOST`. Alamat asli disimpan di `~/nusakas-demo/akses.txt`.
- `connect` mengambil `*kubeconfig*` terbaru dari folder Downloads Windows dan menampilkannya sebagai `~/Downloads/…` (nama user Windows tidak terekam). File kubeconfig yang kosong ditolak dengan pesan yang jelas.
- `start` dan `clone` meng-clone ulang repo ke `~/nusakas-demo/nusa-kas` di setiap take; segmen berikutnya bekerja di folder itu.
- Profil k6 default `jenjang`: beban naik 5 → 30 → 90 transaksi/detik (±4 menit). Panel pemantauan menandai fase NORMAL, RAMAI, dan PROMO. `-i 2` memangkas jeda diam di rekaman sehingga panel tetap padat.
- Tampilan banner: `BANNER=garis` (default, garis tipis tanpa blok warna), `gelap` (latar abu gelap), `teal`, atau `biru` (versi lama yang mencolok).
- Tempo: `TYPE_SPEED=0.05 PAUSE=2.5` untuk lebih lambat. Putar ulang: `asciinema play casts/01-start.cast`. Konversi ke GIF/MP4 untuk editing dengan [agg](https://github.com/asciinema/agg).
- File `.cast` menyimpan semua output terminal. Skrip tidak mencetak isi kubeconfig, tetapi tetap periksa sebelum dibagikan. Jangan merekam output segmen `url`.

## Serah terima ke tim konten (video raw)

Ubah semua rekaman terminal menjadi MP4 1920×1080, 30 fps, tanpa efek tambahan:
```bash
python3 scripts/cast2mp4.py casts/*.cast --outdir video-raw
```
Opsi: `--size 3840x2160` (4K), `--fps 60`, `--no-cursor`.
- **Bingkai otomatis** (default): font dipas ke kolom yang benar-benar terpakai, dan terminal yang tinggi ditampilkan ±34 baris terakhir mengikuti kursor, supaya teks tetap besar walau terminal saat merekam lebar. Matikan dengan `--no-autofit`.
- **Rekaman tanpa `-i 2`?** Pangkas jeda diam saat konversi: `python3 scripts/cast2mp4.py casts/02-load-before.cast --idle-limit 2 --suffix=-ringkas` (load test ±4 menit menjadi ±1 menit). Alatnya (ffmpeg, pyte, pillow) sudah dipasang oleh `scripts/setup-wsl.sh`. Folder `video-raw/` bisa langsung dibuka dari Windows di `Documents\nusa-kas\video-raw`.

Isi paket untuk tim konten:

| File | Isi | Scene di naskah v2 |
|---|---|---|
| `video-raw/01-start.mp4` | Langkah 1–4: kubeconfig → git clone → pasang aplikasi → alamat akses | Scene 4 |
| `video-raw/02-load-before.mp4` | Langkah 5: beban 5 → 30 → 90 transaksi/detik, setelan awal kewalahan | Scene 3 |
| `video-raw/03-after.mp4` | Langkah 6: aktifkan mode siap ramai (HPA, PDB) | Scene 5 (awal) |
| `video-raw/04-load-after.mp4` | Langkah 7: kasir bertambah otomatis, hasil, SEBELUM vs SESUDAH | Scene 5–6 |
| `ui-*.mp4` (screen recorder) | Portal Civo (buat cluster, Load Balancers, Node pools), kasir, dashboard | Scene 1–6 |
| `casts/*.cast` | Rekaman terminal asli, bisa diputar ulang dengan `asciinema play` | Arsip |

Saran nama file rekaman UI: `ui-01-portal-buat-cluster`, `ui-02-kasir-transaksi`, `ui-03-dashboard-before`, `ui-04-portal-node-pools`, `ui-05-dashboard-after`.

Catatan untuk editor:
- Jeda diam lebih dari 2 detik sudah dipangkas saat merekam (`-i 2`), jadi durasi video lebih pendek daripada waktu nyata. Tetap pakai angka waktu yang tampil di panel (0:00–3:40) sebagai acuan cerita.
- IP sudah disamarkan di terminal. Di rekaman UI, blur address bar kalau tidak memakai `DEMO_HOST` atau layar penuh.
- Label "aplikasi demo, data simulasi" wajib tetap terlihat atau ditambahkan sebagai teks layar.
- Angka di video hanya dari kotak hasil k6 rekaman JKT1 ini.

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

Endpoint API: `GET /api/menu`, `POST /api/checkout`, `POST /api/payments/webhook`, `POST /api/events`, `GET /api/orders/{id}`, `GET /api/stats`, `GET /api/info`, `/healthz`, `/readyz`.

**Status transaksi di dashboard** (sudut pandang pelanggan):

| Kartu | Arti | Sumber |
|---|---|---|
| Transaksi sukses | Checkout berhasil dan responsnya sampai ke kasir | Server, dikurangi yang dilaporkan gagal |
| Lambat (> 2 detik) | Sukses, tetapi pelanggan menunggu lebih dari 2 detik | Waktu proses di server |
| Transaksi gagal | Kasir menyerah karena timeout atau error | Laporan dari tablet kasir/k6 via `POST /api/events` (telemetri sisi klien) |
| Tingkat keberhasilan | Persentase checkout yang sukses **dan** cepat | Dihitung dari tiga kartu di atas |

Kegagalan dicatat dari laporan sisi klien karena saat server kewalahan, transaksi bisa selesai di server tetapi responsnya terlambat sampai ke pelanggan. Hanya pihak pelanggan yang tahu transaksinya gagal. Angka gagal di dashboard sama dengan "checkout gagal" di ringkasan k6. Setiap respons membawa header `X-Served-By` berisi nama pod.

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

Jalankan load test jam sibuk (profil `jenjang`, dari dalam cluster region JKT1):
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

### Profil k6 (tingkat beban)

Beban dinyatakan dalam **transaksi (checkout) per detik**, supaya angkanya bisa disebut apa adanya di video.

| Profil | Laju checkout | Gambaran bisnis | Durasi |
|---|---|---|---|
| `normal` | ±5/detik | Jam sibuk vendor POS dengan ±10.000 transaksi/hari | ±2,5 menit |
| `ramai` | ±30/detik | Jam sibuk vendor besar / ratusan outlet ramai | ±2,5 menit |
| `promo` | ±90/detik | Lonjakan promo (gajian, 12.12), 18x jam sibuk biasa | ±2,5 menit |
| **`jenjang`** (default) | 5 → 30 → 90/detik | Hari biasa sampai promo dalam satu uji | ±4 menit |
| `smoke`, `quick`, `lunch`, `peak` | berbasis jumlah outlet virtual | Profil lama | — |

Hitungan acuan: 10.000 transaksi/hari = rata-rata 0,12 transaksi/detik. 5 transaksi/detik adalah lonjakan sesaat di jam sibuk (asumsi konservatif).

Ganti profil: `PROFILE=promo bash scripts/demo.sh load`, atau dari laptop:
`k6 run -e BASE_URL=http://<EXTERNAL-IP> -e PROFILE=normal k6/lunch-rush.js`

## 4. Konfigurasi (env)

| Env | Default | Fungsi |
|---|---|---|
| `MODE` | `all` | `api`, `worker`, atau `all` (lokal) |
| `REDIS_ADDR` | kosong | Kosong = penyimpanan memori (hanya untuk satu proses) |
| `CHECKOUT_CPU_MS` | `15` | Simulasi beban logika bisnis per checkout (memicu HPA) |
| `WORKER_CPU_MS` | `10` | Beban per pembayaran/struk di worker |
| `REGION`, `CLUSTER_NAME` | `JKT1`, `lokal` | Label yang tampil di UI |
| `TIMEZONE` | `Asia/Jakarta` | Zona waktu label jam di dashboard |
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
