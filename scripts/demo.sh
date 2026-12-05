#!/usr/bin/env bash
# Demo terminal NusaKas di Civo Kubernetes — dirancang untuk direkam dengan asciinema.
#
# Segmen (rekam terpisah agar mudah diedit):
#   start    : kubeconfig hasil download → git clone → deploy BEFORE → tampilkan URL akses
#   connect  : pakai kubeconfig hasil "Download kubeconfig" dari portal Civo
#   clone    : git clone repo ke folder kerja demo
#   before   : deploy versi BEFORE (1 replika, CPU 100m)
#   load     : simulasi jam sibuk, default beban 5 → 30 → 90 transaksi/detik (k6 Job di cluster JKT1)
#   after    : deploy versi AFTER (right-sized, HPA, PDB)
#   all      : connect → clone → before → load → after → load
#   clear    : kosongkan data dashboard (restart Redis); aplikasi tetap jalan
#   reset    : hapus namespace nusakas (untuk take ulang)
#   url      : (jangan direkam) tampilkan URL asli + buka browser untuk rekaman UI
#
# Contoh:  asciinema rec -i 2 casts/01-start.cast -c "bash scripts/demo.sh start"
#
# Env opsional:
#   AWAM=1        (default) penjelasan bahasa awam, banner langkah, ringkasan sederhana; AWAM=0 = mode teknis
#   MASK_IP=1     (default) semua IPv4 di output disamarkan; MASK_IP=0 untuk latihan
#   BANNER=garis  (default) judul dengan garis tipis tanpa blok warna | gelap (latar abu gelap) | teal | biru
#   PROFILE=jenjang (default, 5→30→90 transaksi/detik) | normal (±5/dtk) | ramai (±30/dtk) | promo (±90/dtk)
#           profil lama berbasis outlet virtual: smoke | quick | lunch | peak
#   TYPE_SPEED, PAUSE  tempo efek ketik dan jeda (default lebih lambat di mode awam)
#   DEMO_HOST=nusakas-demo.example.com  nama domain (A record → IP LoadBalancer) yang ditampilkan sebagai URL
#   KUBECONFIG_SRC=/path/file   WORKDIR=~/nusakas-demo
set -euo pipefail
export LC_ALL="${LC_ALL:-C.UTF-8}"

SCRIPT_REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORKDIR="${WORKDIR:-$HOME/nusakas-demo}"
REPO_URL="${REPO_URL:-https://github.com/dev-cer/nusa-kas.git}"
# Segmen lanjutan memakai hasil clone di WORKDIR bila ada, agar konsisten dengan rekaman.
# Clone itu diperbarui diam-diam (git pull) supaya manifest dan skrip k6 selalu versi terbaru.
if [[ -d "$WORKDIR/nusa-kas/k8s" ]]; then
  cd "$WORKDIR/nusa-kas"
  case "${1:-all}" in
    start|clone|all) ;;  # clone dibuat ulang di segmen ini
    *) # Folder ini khusus demo, jadi disamakan paksa dengan GitHub (aman walau riwayat repo berubah).
       if ! { git fetch -q origin && git reset -q --hard '@{u}'; } >/dev/null 2>&1; then
         echo "Peringatan: gagal memperbarui $WORKDIR/nusa-kas dari GitHub. Jalankan ulang 'start' bila perlu." >&2
       fi ;;
  esac
else
  cd "$SCRIPT_REPO"
fi

NS=nusakas
KCFG="$HOME/.kube/nusa-kas.yaml"
AWAM="${AWAM:-1}"
MASK_IP="${MASK_IP:-1}"
PROFILE="${PROFILE:-jenjang}"
JOB_DEFAULT_PROFILE=jenjang   # nilai PROFILE di k6/job.yaml
DEMO_HOST="${DEMO_HOST:-}"
if [[ "$AWAM" == 1 ]]; then
  TYPE_SPEED="${TYPE_SPEED:-0.035}"; PAUSE="${PAUSE:-1.8}"
else
  TYPE_SPEED="${TYPE_SPEED:-0.025}"; PAUSE="${PAUSE:-1.2}"
fi
TOTAL_STEPS=7

C_CMT=$'\e[1;36m'; C_CMD=$'\e[1;32m'; C_DIM=$'\e[2m'; C_WARN=$'\e[1;33m'; C_OK=$'\e[1;32m'
C_BAD=$'\e[1;31m'; C_B=$'\e[1m'; C_RST=$'\e[0m'
BANNER="${BANNER:-garis}"
case "$BANNER" in
  gelap) C_BOX=$'\e[1;38;5;117;48;5;236m' ;;  # teks biru muda di latar abu gelap
  teal)  C_BOX=$'\e[1;97;48;5;23m' ;;         # teks putih di latar teal tua
  biru)  C_BOX=$'\e[1;37;44m' ;;              # versi lama (biru terang)
  *)     BANNER=garis; C_BOX="" ;;
esac
C_RULE=$'\e[38;5;37m'                        # warna garis tema "garis" (teal lembut)

# ---------- tampilan ----------
say()      { printf "\n%s# %s%s\n" "$C_CMT" "$*" "$C_RST"; sleep "$PAUSE"; }
note()     { printf "%s%s%s\n" "$C_WARN" "$*" "$C_RST"; }
type_out() { local s="$1" i; for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}"; sleep "$TYPE_SPEED"; done; }
prompt()   { printf "%s$ %s" "$C_CMD" "$C_RST"; type_out "$1"; printf "\n"; sleep 0.4; }
# Samarkan semua alamat IPv4 di output (node, pod, service, LoadBalancer).
# Setiap digit IP diganti "x" dengan panjang sama agar kolom tabel tetap rata.
mask()     { if [[ "$MASK_IP" == 1 ]]; then perl -pe 'BEGIN{$|=1} s/\b(\d{1,3}(?:\.\d{1,3}){3})\b/($1 =~ tr|0-9|x|r)/ge'; else cat; fi; }
ribuan()   { awk -v n="${1:-0}" 'BEGIN{s=sprintf("%d",n); r=""; while(length(s)>3){r="." substr(s,length(s)-2) r; s=substr(s,1,length(s)-3)} print s r}'; }
run()      { prompt "$1"; eval "$1" 2>&1 | mask; sleep "$PAUSE"; }
run_here() { prompt "$1"; eval "$1"; sleep "$PAUSE"; }   # untuk cd/export (tanpa pipe)

# Baris kotak berlatar biru; padding dihitung per karakter (aman untuk "·").
box_line() {
  local t="$1" w="$2" pad
  if [[ "$BANNER" == garis ]]; then
    # Baris kosong menjadi garis tipis; baris teks dicetak tebal tanpa latar.
    if [[ -z "$t" ]]; then printf "%s%s%s\n" "$C_RULE" "$(printf '%*s' "$w" '' | sed 's/ /─/g')" "$C_RST"
    else printf "%s%s%s\n" "$C_B" "$t" "$C_RST"; fi
    return
  fi
  pad=$((w - ${#t})); ((pad < 0)) && pad=0
  printf "%s%s%*s%s\n" "$C_BOX" "$t" "$pad" "" "$C_RST"
}

# Banner langkah besar (mode awam) atau komentar biasa (mode teknis).
step() {
  local n="$1" title="$2" sub="${3:-}"
  [[ "$AWAM" == 1 ]] || return 0
  local line="  LANGKAH $n dari $TOTAL_STEPS  ·  $title  "
  local w=${#line}; ((${#sub} + 4 > w)) && w=$((${#sub} + 4))
  printf "\n\n"; box_line "" "$w"; box_line "$line" "$w"
  if [[ -n "$sub" ]]; then
    if [[ "$BANNER" == garis ]]; then printf "%s  %s%s\n" "$C_DIM" "$sub" "$C_RST"; else box_line "  $sub" "$w"; fi
  fi
  box_line "" "$w"
  sleep "$PAUSE"
}

# Penjelasan bahasa awam setelah perintah.
COLS=$(tput cols 2>/dev/null || echo 100); ((COLS < 60)) && COLS=60; ((COLS > 110)) && COLS=110
# Cetak kalimat penjelas dengan label berwarna dan pembungkusan kata yang rapi.
explain() { # $1 warna, $2 label, $3 teks
  local first=1 l
  while IFS= read -r l; do
    if ((first)); then printf "%s%s%s %s\n" "$1" "$2" "$C_RST" "$l"; first=0; else printf "           %s\n" "$l"; fi
  done < <(fold -s -w $((COLS - 12)) <<<"$3")
}
artinya() { [[ "$AWAM" == 1 ]] && { explain "$C_OK" "✓ Artinya:" "$*"; sleep "$PAUSE"; }; return 0; }

count_pods() { # $1 label app, $2 phase
  kubectl -n $NS get pods -l "app=$1" --field-selector="status.phase=$2" --no-headers 2>/dev/null | wc -l | tr -d ' '
}
count_nodes() { kubectl get nodes --no-headers 2>/dev/null | awk '$2 ~ /^Ready/' | wc -l | tr -d ' '; }

use_kcfg() {
  if [[ ! -s "$KCFG" ]]; then
    echo "Kubeconfig $KCFG belum ada. Jalankan dulu: bash scripts/demo.sh connect" >&2
    exit 1
  fi
  export KUBECONFIG="$KCFG"
}

profil_desc() {
  case "$PROFILE" in
    jenjang) echo "beban naik bertahap: 5 → 30 → 90 transaksi/detik" ;;
    normal) echo "beban jam sibuk biasa: ±5 transaksi/detik (±10.000 transaksi/hari)" ;;
    ramai) echo "beban ramai: ±30 transaksi/detik" ;;
    promo) echo "beban lonjakan promo: ±90 transaksi/detik" ;;
    *) echo "profil $PROFILE (outlet virtual)" ;;
  esac
}
fase() { # $1 = transaksi/detik (bilangan bulat) → "peringkat NAMA nominal"
  if (($1 <= 0)); then echo "0 - 0"; elif (($1 <= 8)); then echo "1 NORMAL 5"; elif (($1 <= 40)); then echo "2 RAMAI 30"; else echo "3 PROMO 90"; fi
}

# ---------- segmen ----------
connect() {
  step 1 "Hubungkan laptop ke cluster Civo" "Pakai kunci akses (kubeconfig) yang diunduh dari portal Civo"
  [[ "$AWAM" == 1 ]] || say "Pakai kubeconfig yang diunduh dari portal Civo (cluster nusa-kas, region JKT1)"
  local src="${KUBECONFIG_SRC:-}"
  if [[ -z "$src" ]]; then
    src=$(ls -t "$HOME"/Downloads/*kubeconfig* /mnt/c/Users/*/Downloads/*kubeconfig* 2>/dev/null | head -1 || true)
  fi
  # Persingkat path Downloads Windows (berisi nama user) menjadi ~/Downloads untuk rekaman.
  if [[ "$src" == /mnt/c/Users/*/Downloads/* && ! -e "$HOME/Downloads" ]]; then
    ln -s "$(dirname "$src")" "$HOME/Downloads" 2>/dev/null || true
  fi
  if [[ -L "$HOME/Downloads" && "$(dirname "$src")" == "$(readlink "$HOME/Downloads")" ]]; then
    src="$HOME/Downloads/$(basename "$src")"
  fi
  if [[ -z "$src" || ! -s "$src" ]]; then
    echo "File kubeconfig tidak ditemukan di folder Downloads. Set KUBECONFIG_SRC=/path/ke/file" >&2
    exit 1
  fi
  if ! grep -q '^current-context: *[^" ]' "$src"; then
    echo "File $src tidak berisi context (kubeconfig kosong). Unduh ulang dari portal Civo." >&2
    exit 1
  fi
  local shown="${src/#$HOME/\~}"
  prompt "mkdir -p ~/.kube && cp $shown ~/.kube/nusa-kas.yaml && chmod 600 ~/.kube/nusa-kas.yaml"
  mkdir -p ~/.kube && cp "$src" ~/.kube/nusa-kas.yaml && chmod 600 ~/.kube/nusa-kas.yaml
  sleep "$PAUSE"
  run_here "export KUBECONFIG=~/.kube/nusa-kas.yaml"
  if [[ "$AWAM" == 1 ]]; then
    run "kubectl get nodes"
    artinya "laptop sudah terhubung ke cluster Civo di Jakarta. Ada $(count_nodes) server siap dipakai."
  else
    run "kubectl config get-contexts"
    run "kubectl get nodes -o wide"
  fi
}

clone() {
  step 2 "Ambil kode aplikasi NusaKas" "Aplikasi kasir demo untuk 500 outlet (data simulasi)"
  [[ "$AWAM" == 1 ]] || say "Ambil kode NusaKas dari GitHub"
  mkdir -p "$WORKDIR"
  rm -rf "$WORKDIR/nusa-kas" "$WORKDIR"/.hasil-*.json
  cd "$WORKDIR"
  run "git clone $REPO_URL"
  run_here "cd nusa-kas"
  run "ls -C"
  artinya "kode aplikasi kasir dan file konfigurasinya sudah ada di laptop."
}

wait_lb() {
  step 4 "Buka akses untuk outlet" "Civo otomatis membuat pintu masuk (LoadBalancer)"
  [[ "$AWAM" == 1 ]] || say "Civo otomatis membuat LoadBalancer untuk kasir dan dashboard"
  prompt "kubectl -n $NS get svc nusakas-api"
  local ip="" i
  for i in $(seq 1 90); do
    ip=$(kubectl -n $NS get svc nusakas-api -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
    [[ -n "$ip" ]] && break
    sleep 4
  done
  kubectl -n $NS get svc nusakas-api 2>&1 | mask
  sleep "$PAUSE"
  if [[ -n "$ip" ]]; then
    # URL asli disimpan ke file (tidak ditampilkan) untuk dibuka saat rekaman UI.
    printf "Kasir     : http://%s/\nDashboard : http://%s/dashboard\n" "$ip" "$ip" > "$WORKDIR/akses.txt" 2>/dev/null || true
    if [[ -n "$DEMO_HOST" ]]; then ip="$DEMO_HOST"; elif [[ "$MASK_IP" == 1 ]]; then ip="xxx.xxx.xxx.xxx"; fi
    printf "\n  %sKasir     :%s %shttp://%s/%s\n  %sDashboard :%s %shttp://%s/dashboard%s\n\n" \
      "$C_B" "$C_RST" "$C_CMD" "$ip" "$C_RST" "$C_B" "$C_RST" "$C_CMD" "$ip" "$C_RST"
    artinya "alamat ini dipakai tablet kasir di semua outlet dan dashboard pemilik usaha."
  else
    note "Alamat belum muncul; cek menu Load Balancers di portal Civo."
  fi
}

before() {
  use_kcfg
  step 3 "Pasang aplikasi ke Civo (pengaturan awal)" "1 kasir digital dengan tenaga terbatas, belum bisa bertambah otomatis"
  [[ "$AWAM" == 1 ]] || say "Deploy NusaKas versi BEFORE: 1 replika API, CPU dibatasi 100m, tanpa autoscaling"
  # Setelan BEFORE tidak punya HPA/PDB; hapus sisa dari setelan AFTER (kalau take diulang),
  # supaya kasir benar-benar hanya 1 dan tidak ditambah otomatis.
  if kubectl -n $NS get hpa,pdb -o name 2>/dev/null | grep -q .; then
    if [[ "$AWAM" == 1 ]]; then
      kubectl -n $NS delete hpa,pdb --all --ignore-not-found >/dev/null 2>&1 || true
    else
      run "kubectl -n $NS delete hpa,pdb --all --ignore-not-found"
    fi
  fi
  run "kubectl apply -k k8s/overlays/before"
  run "kubectl -n $NS rollout status deploy/nusakas-api --timeout=180s"
  if [[ "$AWAM" == 1 ]]; then
    kubectl -n $NS rollout status deploy/nusakas-worker --timeout=180s >/dev/null 2>&1 || true
    run "kubectl -n $NS get pods"
    artinya "aplikasi sudah jalan: $(count_pods nusakas-api Running) kasir digital dan $(count_pods nusakas-worker Running) pemroses pembayaran."
  else
    run "kubectl -n $NS rollout status deploy/nusakas-worker --timeout=180s"
    run "kubectl -n $NS get pods -o wide"
  fi
  wait_lb
}

after() {
  use_kcfg
  step 6 "Aktifkan mode siap ramai di Civo" "Kasir minimal 3, bertambah otomatis sampai 12 saat ramai"
  [[ "$AWAM" == 1 ]] || say "Deploy versi AFTER: resource right-sized, HPA API 3–12, worker 2–6, PDB, rolling update tanpa downtime"
  # Bersihkan HPA/PDB yang dulu terlanjur terbuat di namespace default (bug manifest versi lama).
  kubectl -n default delete hpa,pdb nusakas-api nusakas-worker --ignore-not-found >/dev/null 2>&1 || true
  run "kubectl apply -k k8s/overlays/after"
  run "kubectl -n $NS rollout status deploy/nusakas-api --timeout=240s"
  run "kubectl -n $NS get hpa"
  if ! kubectl -n $NS get hpa nusakas-api >/dev/null 2>&1; then
    note "Peringatan: HPA nusakas-api belum ada. Cek output 'kubectl apply' di atas."
  elif ! kubectl top pods -n $NS >/dev/null 2>&1; then
    note "Peringatan: metrics-server belum menjawab ('kubectl top'), HPA belum bisa membaca CPU. Tunggu 1–2 menit."
  fi
  if [[ "$AWAM" == 1 ]]; then
    artinya "Civo sekarang memantau kesibukan kasir. Kalau ramai, kasir ditambah otomatis; kalau sepi, dikurangi lagi."
  else
    run "kubectl -n $NS get pdb"
    run "kubectl -n $NS get pods -o wide"
  fi
}

monitor() {
  local st api_run api_pend wk nodes logs prog vus el rep prev_rep="" tps tpsi ph_rank ph_name ph_nom prev_ph=0 last_prog="" last_tps=""
  while :; do
    st=$(kubectl -n $NS get job nusakas-lunch-rush -o jsonpath='{.status.succeeded}/{.status.failed}' 2>/dev/null || echo "/")
    [[ "$st" == 1/* || "$st" == */1 ]] && break
    api_run=$(count_pods nusakas-api Running)
    api_pend=$(count_pods nusakas-api Pending)
    wk=$(count_pods nusakas-worker Running)
    nodes=$(count_nodes)
    # Ambil log 30 detik terakhir lalu saring baris progres; saat server kewalahan k6 mencetak
    # ribuan peringatan "Request Failed" yang bisa menenggelamkan baris progres.
    logs=$(kubectl -n $NS logs job/nusakas-lunch-rush --since=30s 2>/dev/null | grep -E '^running|iters/s' || true)
    prog=$(grep -E '^running' <<<"$logs" | tail -1 || true)
    tps=$(grep -oE '[0-9]+\.[0-9]+ iters/s' <<<"$logs" | tail -1 | cut -d' ' -f1 || true)
    # Bila tetap tidak terbaca, pakai nilai terakhir agar panel tidak menampilkan 0:00
    if [[ -z "$prog" && -n "${last_prog:-}" ]]; then prog="$last_prog"; fi
    if [[ -z "$tps" && -n "${last_tps:-}" ]]; then tps="$last_tps"; fi
    [[ -n "$prog" ]] && last_prog="$prog"
    [[ -n "$tps" ]] && last_tps="$tps"
    tpsi=$(awk -v v="${tps:-0}" 'BEGIN{printf "%d", v + 0.5}')
    vus=$(sed -nE 's/.* ([0-9]+)\/[0-9]+ VUs.*/\1/p' <<<"$prog"); vus=$((10#${vus:-0}))
    el=$(sed -nE 's/^running \(([0-9]+m[0-9]+)\.[0-9]s\).*/\1/p' <<<"$prog"); el=${el/m/:}; el=${el:-0:00}
    rep=$(kubectl -n $NS get hpa nusakas-api -o jsonpath='{.status.desiredReplicas}' 2>/dev/null || true)

    if [[ -z "$prog" && -z "$tps" ]]; then sleep 3; continue; fi   # k6 belum mulai
    if [[ "$AWAM" == 1 ]]; then
      if [[ -n "$tps" ]]; then
        read -r ph_rank ph_name ph_nom <<<"$(fase "$tpsi")"
        # Umumkan fase hanya saat beban naik ke tingkat berikutnya (bukan saat turun di akhir).
        if ((ph_rank > ${prev_ph:-0})); then
          printf "\n   %s▶ Fase %s: beban naik ke ±%s transaksi per detik%s\n" "$C_CMT" "$ph_name" "$ph_nom" "$C_RST"
          prev_ph="$ph_rank"
        fi
        printf "%s %5s %s  Beban: %s%3s transaksi/detik%s" "$C_DIM" "$el" "$C_RST" "$C_B" "$tpsi" "$C_RST"
      else
        printf "%s %5s %s  Outlet ramai: %s%3s%s" "$C_DIM" "$el" "$C_RST" "$C_B" "$vus" "$C_RST"
      fi
      printf "  │  Kasir aktif: %s%2s%s" "$C_B" "$api_run" "$C_RST"
      [[ "$api_pend" -gt 0 ]] && printf " %s(+%s antre)%s" "$C_WARN" "$api_pend" "$C_RST"
      printf "  │  Pemroses bayar: %s  │  Server: %s\n" "$wk" "$nodes"
      if [[ -n "$rep" && -n "$prev_rep" && "$rep" -gt "$prev_rep" ]]; then
        printf "        %s↑ Civo menambah kasir otomatis: %s → %s%s\n" "$C_OK" "$prev_rep" "$rep" "$C_RST"
      fi
      if [[ "$api_pend" -gt 0 ]]; then
        printf "        %s! Server penuh. Saatnya tambah server (node) dari portal Civo.%s\n" "$C_WARN" "$C_RST"
      fi
    else
      printf "\n%s── %s ──%s  node Ready: %s │ API Running: %s, Pending: %s │ worker: %s\n" "$C_DIM" "$(date +%H:%M:%S)" "$C_RST" "$nodes" "$api_run" "$api_pend" "$wk"
      kubectl -n $NS get hpa -o jsonpath='{range .items[*]}{.metadata.name} {.status.currentReplicas} {.spec.maxReplicas} {.status.currentMetrics[0].resource.current.averageUtilization}{"\n"}{end}' 2>/dev/null \
        | awk 'NF>=3 {printf "  HPA %-15s replika %s/%s  CPU %s (target 60%%)\n", $1, $2, $3, ($4==""?"-":$4"%")}' || true
      [[ -n "$prog" ]] && printf "  k6 %s\n" "$prog"
      [[ -n "$tps" ]] && printf "  k6 target laju: %s checkout/detik\n" "$tps"
      [[ "$api_pend" -gt 0 ]] && note "  Pod Pending: kapasitas node penuh → tambah node pool di portal Civo"
    fi
    [[ -n "$rep" ]] && prev_rep="$rep"
    sleep 8
  done
}

# Waktu tunggu dalam bahasa awam: "kurang dari 0,1 detik", "0,4 detik", "5,0 detik".
waktu() { awk -v v="${1:-0}" 'BEGIN{ if (v < 100) print "kurang dari 0,1 detik"; else { s=sprintf("%.1f detik", v/1000); gsub(/\./, ",", s); print s } }'; }

json_field() { sed -nE "s/.*\"$2\":(\"?)([^,\"}]*)\1.*/\2/p" <<<"$1"; }

hasil_awam() {
  local js="$1" label="$2"
  local reqs p95 fpct failed ok rps
  reqs=$(json_field "$js" checkouts); p95=$(json_field "$js" p95_ms); fpct=$(json_field "$js" failed_pct)
  failed=$(json_field "$js" failed); ok=$(json_field "$js" thresholds_ok); rps=$(json_field "$js" checkout_rps)
  if [[ -z "$reqs" ]]; then
    note "Ringkasan k6 berformat lama (skrip k6 belum terbaru). Angka bisa tidak cocok dengan dashboard."
    reqs=$(json_field "$js" reqs); rps=$(json_field "$js" rps)
  fi
  local p95s; p95s=$(waktu "$p95")
  local fp; fp=$(tr . , <<<"${fpct:-0}")
  local w=58
  printf "\n"; box_line "" "$w"; box_line "  HASIL SIMULASI JAM SIBUK · $label" "$w"; box_line "" "$w"
  printf "  Beban simulasi               : %s\n" "$(profil_desc)"
  printf "  Checkout diproses            : %s%s%s (rata-rata %s per detik)\n" "$C_B" "$(ribuan "$reqs")" "$C_RST" "$(tr . , <<<"$rps")"
  printf "  Waktu tunggu checkout*       : %s%s%s\n" "$C_B" "$p95s" "$C_RST"
  if awk -v f="${fpct:-0}" 'BEGIN{exit !(f>=1)}'; then
    printf "  Checkout gagal               : %s%s%% (%s transaksi)%s\n" "$C_BAD" "$fp" "$(ribuan "$failed")" "$C_RST"
  else
    printf "  Checkout gagal               : %s%s%% (%s transaksi)%s\n" "$C_OK" "$fp" "$(ribuan "$failed")" "$C_RST"
  fi
  printf "  %s* 95%% pelanggan menunggu kurang dari angka ini%s\n\n" "$C_DIM" "$C_RST"
  local gagal_txt="tidak ada transaksi yang gagal"
  awk -v f="${fpct:-0}" 'BEGIN{exit !(f>0)}' && gagal_txt="$(ribuan "$failed") transaksi gagal"
  awk -v f="${fpct:-0}" 'BEGIN{exit !(f>=5)}' && gagal_txt="banyak transaksi gagal ($fp%)"
  if [[ "$ok" == true ]]; then
    artinya "lancar. Pelanggan terlayani dalam ${p95s} dan ${gagal_txt}, bahkan saat beban promo."
  elif awk -v f="${fpct:-0}" -v p="${p95:-0}" 'BEGIN{exit !(f>=5 || p>=3000)}'; then
    explain "$C_BAD" "✗ Artinya:" "kasir kewalahan. Pelanggan bisa menunggu sampai $p95s di kasir, dan $gagal_txt."
  else
    explain "$C_WARN" "! Artinya:" "mulai melambat. Sebagian pelanggan menunggu $p95s, dan $gagal_txt."
  fi
  sleep "$PAUSE"
  echo "$js" > "$WORKDIR/.hasil-$label.json" 2>/dev/null || true
  if [[ "$label" == SESUDAH && -s "$WORKDIR/.hasil-SEBELUM.json" ]]; then
    bandingkan "$(cat "$WORKDIR/.hasil-SEBELUM.json")" "$js"
  fi
}

bandingkan() {
  local b="$1" a="$2"
  local rb ra pb pa fb fa
  rb=$(json_field "$b" checkouts); ra=$(json_field "$a" checkouts)
  pb=$(json_field "$b" p95_ms); pa=$(json_field "$a" p95_ms)
  fb=$(json_field "$b" failed_pct); fa=$(json_field "$a" failed_pct)
  local gb ga; gb=$(json_field "$b" failed); ga=$(json_field "$a" failed)
  local kali; kali=$(awk -v a="${ra:-0}" -v b="${rb:-1}" -v ga="${ga:-0}" -v gb="${gb:-0}" 'BEGIN{x=b-gb; if(x<1)x=1; printf "%.1f", (a-ga)/x}' | tr . ,)
  local sb sa; sb=$(waktu "$pb"); sa=$(waktu "$pa")
  local w=58
  printf "\n"; box_line "" "$w"; box_line "  SEBELUM vs SESUDAH di Civo Kubernetes" "$w"; box_line "" "$w"
  printf "  %-22s %14s %16s\n" "" "SEBELUM" "SESUDAH"
  printf "  %-22s %14s %s%16s%s\n" "Checkout sukses" "$(ribuan $(( ${rb:-0} - ${gb:-0} )))" "$C_OK" "$(ribuan $(( ${ra:-0} - ${ga:-0} )))" "$C_RST"
  printf "  %-22s %14s %s%22s%s\n" "Waktu tunggu checkout" "$sb" "$C_OK" "$sa" "$C_RST"
  printf "  %-22s %14s %s%16s%s\n\n" "Checkout gagal" "$(tr . , <<<"$fb")%" "$C_OK" "$(tr . , <<<"$fa")%" "$C_RST"
  if awk -v k="${kali/,/.}" 'BEGIN{exit !(k>=1.2)}'; then
    artinya "dengan beban yang sama, setelah mode siap ramai aktif di Civo, checkout yang sukses ${kali}x lebih banyak dan pelanggan menunggu jauh lebih singkat."
  else
    artinya "dengan beban yang sama, setelah mode siap ramai aktif di Civo, pelanggan menunggu jauh lebih singkat dan transaksi gagal berkurang."
  fi
}

load() {
  use_kcfg
  local n=5 label="SEBELUM" profil has_hpa=0
  kubectl -n $NS get hpa nusakas-api >/dev/null 2>&1 && has_hpa=1
  # Label ditentukan dari profil deployment (dipasang oleh overlay before/after); HPA hanya cadangan.
  if [[ -n "$(kubectl -n $NS get deploy -l app=nusakas-api,nusakas/profile=after -o name 2>/dev/null)" ]]; then profil=after
  elif [[ -n "$(kubectl -n $NS get deploy -l app=nusakas-api,nusakas/profile=before -o name 2>/dev/null)" ]]; then profil=before
  else profil=""; fi
  if [[ "$profil" == after || ( -z "$profil" && "$has_hpa" == 1 ) ]]; then n=7; label="SESUDAH"; fi
  if [[ "$profil" == after && "$has_hpa" == 0 ]]; then
    note "Peringatan: setelan AFTER aktif tetapi HPA tidak ditemukan, jadi kasir tidak akan bertambah otomatis."
    note "Jalankan ulang: bash scripts/demo.sh after   (lalu cek: kubectl -n $NS get hpa)"
  fi
  step "$n" "Uji jam sibuk: $(profil_desc)" "Simulasi dijalankan dari dalam cluster Civo Jakarta (data simulasi)"
  [[ "$AWAM" == 1 ]] || say "Load test k6 dari dalam cluster JKT1: profil $PROFILE ($(profil_desc))"
  if [[ "$AWAM" == 1 ]]; then
    kubectl -n $NS delete job nusakas-lunch-rush --ignore-not-found --wait=true >/dev/null 2>&1 || true
  else
    run "kubectl -n $NS delete job nusakas-lunch-rush --ignore-not-found"
  fi
  if [[ "$PROFILE" == "$JOB_DEFAULT_PROFILE" ]]; then
    run "kubectl apply -k k6"
  else
    run "kubectl -n $NS create configmap nusakas-k6-script --from-file=k6/lunch-rush.js --dry-run=client -o yaml | kubectl apply -f -"
    run "sed 's/value: $JOB_DEFAULT_PROFILE/value: $PROFILE/' k6/job.yaml | kubectl -n $NS apply -f -"
  fi
  if [[ "$AWAM" == 1 ]]; then
    artinya "transaksi simulasi mulai masuk ke aplikasi kasir: $(profil_desc)."
    say "Pantau kesibukan kasir selama simulasi"
  else
    say "Memantau pod, HPA, dan progres k6 selama load test"
  fi
  monitor
  local logs js
  logs=$(kubectl -n $NS logs job/nusakas-lunch-rush 2>/dev/null || true)
  js=$(grep 'NUSAKAS_SUMMARY' <<<"$logs" | sed 's/^.*NUSAKAS_SUMMARY //' | tail -1)
  if [[ "$AWAM" == 1 && -n "$js" ]]; then
    hasil_awam "$js" "$label"
  else
    say "Ringkasan hasil k6"
    run "kubectl -n $NS logs job/nusakas-lunch-rush | grep -v NUSAKAS_SUMMARY | sed -n '/NusaKas lunch-rush/,\$p'"
  fi
}

url() {
  use_kcfg
  local ip host
  ip=$(kubectl -n $NS get svc nusakas-api -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
  if [[ -z "$ip" ]]; then echo "LoadBalancer belum punya IP. Jalankan dulu: bash scripts/demo.sh start" >&2; exit 1; fi
  host="${DEMO_HOST:-$ip}"
  echo "JANGAN DIREKAM: layar ini menampilkan alamat asli."
  echo "  IP LoadBalancer : $ip"
  echo "  Kasir           : http://$host/"
  echo "  Dashboard       : http://$host/dashboard"
  [[ -n "$DEMO_HOST" ]] && echo "  (pastikan A record $DEMO_HOST → $ip sudah aktif)"
  if command -v cmd.exe >/dev/null 2>&1; then
    cmd.exe /c start "" "http://$host/dashboard" >/dev/null 2>&1 || true
    cmd.exe /c start "" "http://$host/" >/dev/null 2>&1 || true
    echo "Browser Windows dibuka untuk kasir dan dashboard."
  fi
  return 0
}

clear_data() {
  use_kcfg
  say "Kosongkan data dashboard (omzet, order, sukses/gagal). Aplikasi tetap berjalan"
  run "kubectl -n $NS rollout restart deploy/redis"
  run "kubectl -n $NS rollout status deploy/redis --timeout=120s"
  # API dan worker menyambung ulang ke Redis secara otomatis; beri waktu beberapa detik.
  sleep 5
  artinya "dashboard kembali ke nol, siap untuk uji berikutnya."
}

reset() {
  use_kcfg
  say "Reset: hapus namespace nusakas (LoadBalancer ikut terhapus)"
  run "kubectl delete namespace $NS --ignore-not-found --wait=true"
}

case "${1:-all}" in
  start) connect; clone; before ;;
  connect) connect ;;
  clone) clone ;;
  before) before ;;
  load) load ;;
  after) after ;;
  clear) clear_data ;;
  reset) reset ;;
  url) url ;;
  all) connect; clone; before; load; after; load ;;
  *) echo "Pemakaian: bash scripts/demo.sh {start|connect|clone|before|load|after|all|clear|reset|url}" >&2; exit 2 ;;
esac
printf "\n"
