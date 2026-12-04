#!/usr/bin/env bash
# Demo terminal NusaKas di Civo Kubernetes — dirancang untuk direkam dengan asciinema.
#
# Segmen (rekam terpisah agar mudah diedit):
#   connect  : pakai kubeconfig hasil "Download kubeconfig" dari portal Civo
#   before   : deploy versi BEFORE (1 replika, CPU 100m)
#   load     : load test jam makan siang (k6 Job di dalam cluster JKT1)
#   after    : deploy versi AFTER (right-sized, HPA, PDB)
#   all      : connect → before → load → after → load
#   reset    : hapus namespace nusakas (untuk take ulang)
#
# Contoh:  asciinema rec -i 2 casts/02-before.cast -c "bash scripts/demo.sh before"
# Env opsional: PROFILE=quick|smoke|lunch|peak  KUBECONFIG_SRC=/path/file  TYPE_SPEED=0.025  PAUSE=1.2
set -euo pipefail
cd "$(dirname "$0")/.."

NS=nusakas
KCFG="${KCFG:-$HOME/.kube/nusa-kas.yaml}"
PROFILE="${PROFILE:-quick}"
TYPE_SPEED="${TYPE_SPEED:-0.025}"
PAUSE="${PAUSE:-1.2}"

C_CMT=$'\e[1;36m'; C_CMD=$'\e[1;32m'; C_DIM=$'\e[2m'; C_WARN=$'\e[1;33m'; C_RST=$'\e[0m'

say()      { printf "\n%s# %s%s\n" "$C_CMT" "$*" "$C_RST"; sleep "$PAUSE"; }
note()     { printf "%s%s%s\n" "$C_WARN" "$*" "$C_RST"; }
type_out() { local s="$1" i; for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}"; sleep "$TYPE_SPEED"; done; }
prompt()   { printf "%s$ %s" "$C_CMD" "$C_RST"; type_out "$1"; printf "\n"; sleep 0.4; }
run()      { prompt "$1"; eval "$1"; sleep "$PAUSE"; }

use_kcfg() {
  if [[ ! -s "$KCFG" ]]; then
    echo "Kubeconfig $KCFG belum ada. Jalankan dulu: bash scripts/demo.sh connect" >&2
    exit 1
  fi
  export KUBECONFIG="$KCFG"
}

connect() {
  say "1. Pakai kubeconfig yang diunduh dari portal Civo (cluster nusa-kas, region JKT1)"
  local src="${KUBECONFIG_SRC:-}"
  if [[ -z "$src" ]]; then
    src=$(ls -t "$HOME"/Downloads/*kubeconfig* /mnt/c/Users/*/Downloads/*kubeconfig* 2>/dev/null | head -1 || true)
  fi
  if [[ -z "$src" || ! -s "$src" ]]; then
    echo "File kubeconfig tidak ditemukan di folder Downloads. Set KUBECONFIG_SRC=/path/ke/file" >&2
    exit 1
  fi
  if ! grep -q '^current-context: *[^" ]' "$src"; then
    echo "File $src tidak berisi context (kubeconfig kosong). Unduh ulang dari portal Civo." >&2
    exit 1
  fi
  run "mkdir -p ~/.kube && cp \"$src\" $KCFG && chmod 600 $KCFG"
  run "export KUBECONFIG=$KCFG"
  run "kubectl config get-contexts"
  run "kubectl get nodes -o wide"
}

wait_lb() {
  say "Civo otomatis membuat LoadBalancer untuk kasir dan dashboard"
  prompt "kubectl -n $NS get svc nusakas-api"
  local ip="" i
  for i in $(seq 1 90); do
    ip=$(kubectl -n $NS get svc nusakas-api -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
    [[ -n "$ip" ]] && break
    sleep 4
  done
  kubectl -n $NS get svc nusakas-api
  if [[ -n "$ip" ]]; then
    printf "\n  Kasir     : %shttp://%s/%s\n  Dashboard : %shttp://%s/dashboard%s\n" "$C_CMD" "$ip" "$C_RST" "$C_CMD" "$ip" "$C_RST"
  else
    note "EXTERNAL-IP belum muncul; cek menu Load Balancers di portal Civo."
  fi
  sleep "$PAUSE"
}

before() {
  use_kcfg
  say "2. Deploy NusaKas versi BEFORE: 1 replika API, CPU dibatasi 100m, tanpa autoscaling"
  run "kubectl apply -k k8s/overlays/before"
  run "kubectl -n $NS rollout status deploy/nusakas-api --timeout=180s"
  run "kubectl -n $NS rollout status deploy/nusakas-worker --timeout=180s"
  run "kubectl -n $NS get pods -o wide"
  wait_lb
}

after() {
  use_kcfg
  say "4. Deploy versi AFTER: resource right-sized, HPA API 3–12, worker 2–6, PDB, rolling update tanpa downtime"
  run "kubectl apply -k k8s/overlays/after"
  run "kubectl -n $NS rollout status deploy/nusakas-api --timeout=240s"
  run "kubectl -n $NS get hpa,pdb"
  run "kubectl -n $NS get pods -o wide"
}

monitor() {
  local st api_run api_pend wk nodes
  while :; do
    st=$(kubectl -n $NS get job nusakas-lunch-rush -o jsonpath='{.status.succeeded}/{.status.failed}' 2>/dev/null || echo "/")
    [[ "$st" == 1/* || "$st" == */1 ]] && break
    api_run=$(kubectl -n $NS get pods -l app=nusakas-api --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')
    api_pend=$(kubectl -n $NS get pods -l app=nusakas-api --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l | tr -d ' ')
    wk=$(kubectl -n $NS get pods -l app=nusakas-worker --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')
    nodes=$(kubectl get nodes --no-headers 2>/dev/null | grep -c ' Ready' || true)
    printf "\n%s── %s ──%s  node Ready: %s │ API Running: %s, Pending: %s │ worker: %s\n" "$C_DIM" "$(date +%H:%M:%S)" "$C_RST" "$nodes" "$api_run" "$api_pend" "$wk"
    kubectl -n $NS get hpa -o jsonpath='{range .items[*]}{.metadata.name} {.status.currentReplicas} {.spec.maxReplicas} {.status.currentMetrics[0].resource.current.averageUtilization}{"\n"}{end}' 2>/dev/null \
      | awk 'NF>=3 {printf "  HPA %-15s replika %s/%s  CPU %s (target 60%%)\n", $1, $2, $3, ($4==""?"-":$4"%")}' || true
    kubectl -n $NS logs job/nusakas-lunch-rush --tail=200 2>/dev/null | grep -E '^running' | tail -1 | sed 's/^/  k6 /' || true
    if [[ "$api_pend" -gt 0 ]]; then
      note "  Pod Pending: kapasitas node penuh → tambah node pool di portal Civo"
    fi
    sleep 8
  done
}

load() {
  use_kcfg
  say "3. Simulasi jam makan siang: 500 outlet checkout bersamaan, k6 dijalankan dari dalam cluster JKT1 (profil: $PROFILE)"
  run "kubectl -n $NS delete job nusakas-lunch-rush --ignore-not-found"
  run "kubectl -n $NS create configmap nusakas-k6-script --from-file=k6/lunch-rush.js --dry-run=client -o yaml | kubectl apply -f -"
  run "sed 's/value: lunch/value: $PROFILE/' k6/job.yaml | kubectl -n $NS apply -f -"
  say "Memantau pod, HPA, dan progres k6 selama load test"
  monitor
  say "Ringkasan hasil k6"
  run "kubectl -n $NS logs job/nusakas-lunch-rush | grep -E 'checks|http_req_duration|http_req_failed|http_reqs|iterations'"
}

reset() {
  use_kcfg
  say "Reset: hapus namespace nusakas (LoadBalancer ikut terhapus)"
  run "kubectl delete namespace $NS --ignore-not-found --wait=true"
}

case "${1:-all}" in
  connect) connect ;;
  before) before ;;
  load) load ;;
  after) after ;;
  reset) reset ;;
  all) connect; before; load; after; load ;;
  *) echo "Pemakaian: bash scripts/demo.sh {connect|before|load|after|all|reset}" >&2; exit 2 ;;
esac
printf "\n"
