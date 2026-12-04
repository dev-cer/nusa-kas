package main

// NusaKas — aplikasi demo POS SaaS multi-outlet untuk Civo Kubernetes.
// Semua data adalah simulasi. Pembayaran QRIS hanya disimulasikan (tidak ada gateway sungguhan).

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"os/signal"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
	_ "time/tzdata" // database zona waktu ikut di-embed (image distroless tidak punya tzdata)
)

//go:embed web
var webFS embed.FS

var version = "dev"

// loc: zona waktu untuk label jam di UI (default WIB). Ubah lewat env TIMEZONE.
var loc = func() *time.Location {
	l, err := time.LoadLocation(env("TIMEZONE", "Asia/Jakarta"))
	if err != nil {
		return time.UTC
	}
	return l
}()

const (
	keyOrders   = "nk:orders_total"
	keyPaid     = "nk:paid_total"
	keyRevenue  = "nk:revenue_total"
	keyReceipts = "nk:receipts_total"
	keyRecent   = "nk:recent"
	keyOK       = "nk:ok_total"
	keySlow     = "nk:slow_total"
	keyFailed   = "nk:failed_total"
	keyAbandon  = "nk:abandoned_total"
	keyOutlets  = "nk:outlet_revenue"
	keyPods     = "nk:pods"
	keyPodReq   = "nk:pod_requests"
	qPayments   = "nk:q:payments"
	qJobs       = "nk:q:jobs"
)

type MenuItem struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Cat   string `json:"cat"`
	Price int64  `json:"price"`
	Icon  string `json:"icon"`
}

var menu = []MenuItem{
	{"kopi-aren", "Kopi Susu Gula Aren", "Minuman", 22000, "☕"},
	{"americano", "Americano", "Minuman", 20000, "☕"},
	{"matcha", "Matcha Latte", "Minuman", 28000, "🍵"},
	{"teh-manis", "Es Teh Manis", "Minuman", 8000, "🧋"},
	{"jeruk", "Es Jeruk", "Minuman", 12000, "🍊"},
	{"air", "Air Mineral", "Minuman", 6000, "💧"},
	{"nasgor", "Nasi Goreng NusaKas", "Makanan", 28000, "🍳"},
	{"mie-ayam", "Mie Ayam", "Makanan", 22000, "🍜"},
	{"geprek", "Ayam Geprek", "Makanan", 25000, "🍗"},
	{"soto", "Soto Ayam", "Makanan", 25000, "🍲"},
	{"roti-bakar", "Roti Bakar Cokelat", "Camilan", 18000, "🍞"},
	{"pisgor", "Pisang Goreng", "Camilan", 15000, "🍌"},
}

var menuByID = func() map[string]MenuItem {
	m := map[string]MenuItem{}
	for _, it := range menu {
		m[it.ID] = it
	}
	return m
}()

var cities = []string{"Jakarta Selatan", "Jakarta Pusat", "Bandung", "Surabaya", "Medan", "Semarang",
	"Yogyakarta", "Denpasar", "Makassar", "Bekasi", "Tangerang", "Depok", "Bogor", "Malang", "Palembang", "Balikpapan"}

const outletCount = 500

var outletRe = regexp.MustCompile(`^NK-\d{3}$`)

func outletName(code string) string {
	n, _ := strconv.Atoi(strings.TrimPrefix(code, "NK-"))
	return "NusaKas " + cities[n%len(cities)] + " #" + strconv.Itoa(n)
}

type App struct {
	kv          KV
	pod         string
	role        string
	region      string
	cluster     string
	storage     string
	cpuMs       int
	workerCpuMs int
	reqs        atomic.Int64
	ready       atomic.Bool
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func envInt(k string, def int) int {
	if v, err := strconv.Atoi(os.Getenv(k)); err == nil {
		return v
	}
	return def
}

func main() {
	host, _ := os.Hostname()
	app := &App{
		pod:         env("POD_NAME", host),
		role:        env("MODE", "all"), // api | worker | all
		region:      env("REGION", "JKT1"),
		cluster:     env("CLUSTER_NAME", "lokal"),
		cpuMs:       envInt("CHECKOUT_CPU_MS", 15),
		workerCpuMs: envInt("WORKER_CPU_MS", 10),
	}
	if addr := os.Getenv("REDIS_ADDR"); addr != "" {
		app.kv = &redisKV{c: newRedis(addr, 64)}
		app.storage = "redis"
	} else {
		app.kv = newMemKV()
		app.storage = "memory"
		if app.role != "all" {
			log.Printf("peringatan: REDIS_ADDR kosong, mode %s memakai memori lokal", app.role)
		}
	}
	log.Printf("NusaKas %s mulai: role=%s pod=%s storage=%s region=%s", version, app.role, app.pod, app.storage, app.region)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	go app.heartbeat(ctx)
	if app.role == "worker" || app.role == "all" {
		go app.worker(ctx)
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("ok")) })
	mux.HandleFunc("GET /readyz", app.readyz)
	if app.role != "worker" {
		app.routes(mux)
	}
	srv := &http.Server{Addr: ":" + env("PORT", "8080"), Handler: app.middleware(mux),
		ReadHeaderTimeout: 5 * time.Second}

	app.ready.Store(true)
	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatal(err)
		}
	}()
	<-ctx.Done()
	// Graceful shutdown: tandai tidak siap, beri waktu Service melepas endpoint, lalu tutup.
	app.ready.Store(false)
	log.Print("SIGTERM diterima, graceful shutdown…")
	time.Sleep(time.Duration(envInt("SHUTDOWN_DELAY_SEC", 5)) * time.Second)
	sctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = srv.Shutdown(sctx)
}

func (a *App) routes(mux *http.ServeMux) {
	mux.HandleFunc("GET /api/info", a.info)
	mux.HandleFunc("GET /api/menu", a.menu)
	mux.HandleFunc("POST /api/checkout", a.checkout)
	mux.HandleFunc("POST /api/payments/webhook", a.webhook)
	mux.HandleFunc("GET /api/orders/{id}", a.order)
	mux.HandleFunc("POST /api/events", a.event)
	mux.HandleFunc("GET /api/stats", a.stats)

	sub, _ := fs.Sub(webFS, "web")
	files := http.FileServer(http.FS(sub))
	mux.HandleFunc("GET /dashboard", func(w http.ResponseWriter, r *http.Request) {
		r2 := r.Clone(r.Context())
		r2.URL.Path = "/dashboard.html"
		files.ServeHTTP(w, r2)
	})
	mux.Handle("GET /", files)
}

func (a *App) middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Served-By", a.pod)
		if strings.HasPrefix(r.URL.Path, "/api/") {
			a.reqs.Add(1)
			w.Header().Set("Cache-Control", "no-store")
		}
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, code int, v interface{}) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

func (a *App) readyz(w http.ResponseWriter, r *http.Request) {
	if !a.ready.Load() {
		fail(w, 503, "shutting down")
		return
	}
	if err := a.kv.Ping(); err != nil {
		fail(w, 503, "storage: "+err.Error())
		return
	}
	w.Write([]byte("ready"))
}

func (a *App) info(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, map[string]interface{}{
		"app": "NusaKas", "version": version, "pod": a.pod, "region": a.region,
		"cluster": a.cluster, "storage": a.storage, "demo": true,
	})
}

func (a *App) menu(w http.ResponseWriter, r *http.Request) {
	type outlet struct {
		Code string `json:"code"`
		Name string `json:"name"`
	}
	var outs []outlet
	for i := 1; i <= 20; i++ {
		c := fmt.Sprintf("NK-%03d", i)
		outs = append(outs, outlet{c, outletName(c)})
	}
	writeJSON(w, 200, map[string]interface{}{"items": menu, "outlets": outs, "outlet_count": outletCount})
}

// burnCPU mensimulasikan logika bisnis (pajak, promo, validasi stok) agar beban CPU realistis untuk demo HPA.
func burnCPU(ms int) {
	if ms <= 0 {
		return
	}
	deadline := time.Now().Add(time.Duration(ms) * time.Millisecond)
	buf := make([]byte, 256)
	for time.Now().Before(deadline) {
		s := sha256.Sum256(buf)
		copy(buf, s[:])
	}
}

func newOrderID() string {
	b := make([]byte, 3)
	_, _ = rand.Read(b)
	return "NK" + strings.ToUpper(strconv.FormatInt(time.Now().UnixMilli(), 36)) + strings.ToUpper(hex.EncodeToString(b))
}

type checkoutReq struct {
	Outlet string `json:"outlet"`
	Method string `json:"method"`
	Items  []struct {
		ID  string `json:"id"`
		Qty int64  `json:"qty"`
	} `json:"items"`
}

func minuteKey(prefix string, t time.Time) string {
	return prefix + strconv.FormatInt(t.Unix()/60, 10)
}

// slowThreshold: checkout yang sukses tetapi lebih lama dari ini dihitung "lambat".
const slowThreshold = 2 * time.Second

// recordFail mencatat transaksi gagal yang dilaporkan tablet kasir (timeout/error di sisi pelanggan).
func (a *App) recordFail(now time.Time) {
	_ = a.kv.IncrBy(keyFailed, 1, 0)
	_ = a.kv.IncrBy(minuteKey("nk:fail:", now), 1, 1200)
}

func (a *App) checkout(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	var req checkoutReq
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16)).Decode(&req); err != nil {
		fail(w, 400, "body tidak valid")
		return
	}
	if !outletRe.MatchString(req.Outlet) {
		fail(w, 400, "outlet tidak valid (format NK-001…NK-500)")
		return
	}
	if req.Method != "qris" && req.Method != "cash" {
		fail(w, 400, "method harus qris atau cash")
		return
	}
	if len(req.Items) == 0 || len(req.Items) > 30 {
		fail(w, 400, "item kosong atau terlalu banyak")
		return
	}
	var subtotal int64
	type line struct {
		Name  string `json:"name"`
		Qty   int64  `json:"qty"`
		Price int64  `json:"price"`
	}
	var lines []line
	for _, it := range req.Items {
		m, ok := menuByID[it.ID]
		if !ok || it.Qty < 1 || it.Qty > 50 {
			fail(w, 400, "item tidak valid: "+it.ID)
			return
		}
		subtotal += m.Price * it.Qty
		lines = append(lines, line{m.Name, it.Qty, m.Price})
	}
	burnCPU(a.cpuMs)
	// Kalau pelanggan sudah menyerah (timeout), order tidak disimpan. Kegagalan dihitung dari laporan
	// tablet kasir lewat /api/events, karena hanya sisi pelanggan yang tahu transaksinya gagal.
	if r.Context().Err() != nil {
		_ = a.kv.IncrBy(keyAbandon, 1, 0)
		_ = a.kv.IncrBy(minuteKey("nk:aband:", time.Now()), 1, 1200)
		return
	}
	tax := subtotal * 11 / 100 // PPN 11% (simulasi)
	total := subtotal + tax
	now := time.Now()
	id := newOrderID()
	status := "PENDING"
	if req.Method == "cash" {
		status = "PAID"
	}
	linesJSON, _ := json.Marshal(lines)
	err := a.kv.HSet("nk:order:"+id, map[string]string{
		"id": id, "outlet": req.Outlet, "method": req.Method, "status": status,
		"subtotal": strconv.FormatInt(subtotal, 10), "tax": strconv.FormatInt(tax, 10),
		"total": strconv.FormatInt(total, 10), "lines": string(linesJSON),
		"created": now.Format(time.RFC3339), "created_by": a.pod,
	}, 3600)
	if err == nil {
		err = a.kv.IncrBy(keyOrders, 1, 0)
	}
	if err == nil {
		err = a.kv.IncrBy(minuteKey("nk:tpm:", now), 1, 1200)
	}
	if err == nil && req.Method == "cash" {
		err = a.recordPayment(id, req.Outlet, total, now)
		if err == nil {
			err = a.kv.LPush(qJobs, `{"type":"receipt","order_id":"`+id+`"}`)
		}
	}
	if err != nil {
		fail(w, 503, "storage: "+err.Error())
		return
	}
	elapsed := time.Since(start)
	_ = a.kv.IncrBy(keyOK, 1, 0)
	_ = a.kv.IncrBy(minuteKey("nk:ok:", now), 1, 1200)
	if elapsed > slowThreshold {
		_ = a.kv.IncrBy(keySlow, 1, 0)
		_ = a.kv.IncrBy(minuteKey("nk:slow:", now), 1, 1200)
	}
	recent, _ := json.Marshal(map[string]interface{}{"id": id, "outlet": req.Outlet, "total": total,
		"method": req.Method, "time": now.In(loc).Format("15:04:05"), "pod": a.pod, "ms": elapsed.Milliseconds()})
	_ = a.kv.LPushTrim(keyRecent, string(recent), 25)

	resp := map[string]interface{}{"order_id": id, "outlet": req.Outlet, "outlet_name": outletName(req.Outlet),
		"status": status, "subtotal": subtotal, "tax": tax, "total": total, "lines": lines, "served_by": a.pod}
	if req.Method == "qris" {
		resp["qris_payload"] = "QRIS-SIMULASI|" + id + "|" + strconv.FormatInt(total, 10)
	}
	writeJSON(w, 201, resp)
}

func (a *App) recordPayment(id, outlet string, total int64, now time.Time) error {
	if err := a.kv.IncrBy(keyPaid, 1, 0); err != nil {
		return err
	}
	if err := a.kv.IncrBy(keyRevenue, total, 0); err != nil {
		return err
	}
	if err := a.kv.IncrBy(minuteKey("nk:rpm:", now), total, 1200); err != nil {
		return err
	}
	return a.kv.ZIncrBy(keyOutlets, outlet, float64(total))
}

// webhook menerima callback pembayaran QRIS (SIMULASI) dan memasukkannya ke antrean,
// sehingga lonjakan callback tidak memblokir kasir dan tidak ada notifikasi yang hilang.
func (a *App) webhook(w http.ResponseWriter, r *http.Request) {
	var req struct {
		OrderID string `json:"order_id"`
		Status  string `json:"status"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<12)).Decode(&req); err != nil || req.OrderID == "" {
		fail(w, 400, "order_id wajib")
		return
	}
	if req.Status == "" {
		req.Status = "PAID"
	}
	msg, _ := json.Marshal(req)
	if err := a.kv.LPush(qPayments, string(msg)); err != nil {
		fail(w, 503, "storage: "+err.Error())
		return
	}
	writeJSON(w, 202, map[string]interface{}{"queued": true, "order_id": req.OrderID})
}

// event menerima laporan dari tablet kasir (client-side telemetry), misalnya checkout gagal karena timeout.
func (a *App) event(w http.ResponseWriter, r *http.Request) {
	var ev struct {
		Type   string `json:"type"`
		Reason string `json:"reason"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<12)).Decode(&ev); err != nil {
		fail(w, 400, "body tidak valid")
		return
	}
	switch ev.Type {
	case "checkout_failed":
		a.recordFail(time.Now())
	default:
		fail(w, 400, "type tidak dikenal")
		return
	}
	writeJSON(w, 202, map[string]bool{"recorded": true})
}

func (a *App) order(w http.ResponseWriter, r *http.Request) {
	o, err := a.kv.HGetAll("nk:order:" + r.PathValue("id"))
	if err != nil {
		fail(w, 503, "storage: "+err.Error())
		return
	}
	if len(o) == 0 {
		fail(w, 404, "order tidak ditemukan")
		return
	}
	o["outlet_name"] = outletName(o["outlet"])
	writeJSON(w, 200, o)
}

func (a *App) stats(w http.ResponseWriter, r *http.Request) {
	now := time.Now()
	totals, err := a.kv.MGetInt([]string{keyOrders, keyPaid, keyRevenue, keyReceipts, keyOK, keySlow, keyFailed, keyAbandon})
	if err != nil {
		fail(w, 503, "storage: "+err.Error())
		return
	}
	const mins = 15
	var tk, rk, ok, sl, fk, ab, labels []string
	for i := mins - 1; i >= 0; i-- {
		t := now.Add(-time.Duration(i) * time.Minute)
		tk = append(tk, minuteKey("nk:tpm:", t))
		rk = append(rk, minuteKey("nk:rpm:", t))
		ok = append(ok, minuteKey("nk:ok:", t))
		sl = append(sl, minuteKey("nk:slow:", t))
		fk = append(fk, minuteKey("nk:fail:", t))
		ab = append(ab, minuteKey("nk:aband:", t))
		labels = append(labels, t.In(loc).Format("15:04"))
	}
	tpm, _ := a.kv.MGetInt(tk)
	rpm, _ := a.kv.MGetInt(rk)
	okm, _ := a.kv.MGetInt(ok)
	slm, _ := a.kv.MGetInt(sl)
	flm, _ := a.kv.MGetInt(fk)
	abm, _ := a.kv.MGetInt(ab)
	series := make([]map[string]interface{}, mins)
	for i := range series {
		succ, slow := customerView(okm[i], slm[i], flm[i], abm[i])
		series[i] = map[string]interface{}{"minute": labels[i], "orders": tpm[i], "revenue": rpm[i],
			"ok": succ, "slow": slow, "failed": flm[i]}
	}
	succT, slowT := customerView(totals[4], totals[5], totals[6], totals[7])
	qp, _ := a.kv.LLen(qPayments)
	qj, _ := a.kv.LLen(qJobs)

	top, _ := a.kv.ZTop(keyOutlets, 5)
	var outlets []map[string]interface{}
	for _, z := range top {
		outlets = append(outlets, map[string]interface{}{"code": z.Member, "name": outletName(z.Member), "revenue": int64(z.Score)})
	}
	var recent []json.RawMessage
	rs, _ := a.kv.LRange(keyRecent, 12)
	for _, s := range rs {
		recent = append(recent, json.RawMessage(s))
	}
	pods, _ := a.kv.ZAll(keyPods)
	reqs, _ := a.kv.HGetAll(keyPodReq)
	var podList []map[string]interface{}
	for _, p := range pods {
		age := now.Unix() - int64(p.Score)
		if age > 15 {
			continue
		}
		role, name, _ := strings.Cut(p.Member, "|")
		n, _ := strconv.ParseInt(reqs[name], 10, 64)
		podList = append(podList, map[string]interface{}{"name": name, "role": role, "last_seen_sec": age, "requests": n})
	}
	writeJSON(w, 200, map[string]interface{}{
		"orders_total": totals[0], "paid_total": totals[1], "revenue_total": totals[2], "receipts_total": totals[3],
		"ok_total": succT, "slow_total": slowT, "failed_total": totals[6],
		"queue_payments": qp, "queue_jobs": qj, "series": series, "top_outlets": outlets,
		"recent": recent, "pods": podList, "served_by": a.pod, "region": a.region, "cluster": a.cluster,
		"outlet_count": outletCount,
	})
}

// customerView menghitung angka dari sudut pandang pelanggan. Transaksi yang dilaporkan gagal oleh tablet
// kasir tetapi sempat diselesaikan server (respons datang terlambat) tidak dihitung sukses.
func customerView(ok, slow, failed, abandoned int64) (success, slowSuccess int64) {
	late := failed - abandoned
	if late < 0 {
		late = 0
	}
	success = ok - late
	if success < 0 {
		success = 0
	}
	slowSuccess = slow - late // yang terlambat sampai ke pelanggan hampir selalu juga lambat di server
	if slowSuccess < 0 {
		slowSuccess = 0
	}
	if slowSuccess > success {
		slowSuccess = success
	}
	return success, slowSuccess
}

// heartbeat mendaftarkan pod ke dashboard (terlihat saat HPA menambah/mengurangi replika).
func (a *App) heartbeat(ctx context.Context) {
	t := time.NewTicker(3 * time.Second)
	defer t.Stop()
	for {
		now := float64(time.Now().Unix())
		role := a.role
		if role == "all" {
			role = "api"
		}
		if err := a.kv.ZAdd(keyPods, role+"|"+a.pod, now); err != nil {
			log.Printf("heartbeat: %v", err)
		}
		_ = a.kv.ZRemBelow(keyPods, now-60)
		if n := a.reqs.Swap(0); n > 0 {
			if err := a.kv.HIncrBy(keyPodReq, a.pod, n); err != nil {
				a.reqs.Add(n)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// worker memproses antrean pembayaran (callback QRIS simulasi) dan pekerjaan struk.
func (a *App) worker(ctx context.Context) {
	log.Print("worker siap memproses antrean")
	for ctx.Err() == nil {
		key, val, ok, err := a.kv.BRPop(2*time.Second, qPayments, qJobs)
		if err != nil {
			log.Printf("worker: %v", err)
			time.Sleep(time.Second)
			continue
		}
		if !ok {
			continue
		}
		if a.role == "worker" {
			a.reqs.Add(1)
		}
		switch key {
		case qPayments:
			a.handlePayment(val)
		case qJobs:
			burnCPU(a.workerCpuMs)
			_ = a.kv.IncrBy(keyReceipts, 1, 0)
		}
	}
}

func (a *App) handlePayment(val string) {
	var msg struct {
		OrderID string `json:"order_id"`
		Status  string `json:"status"`
	}
	if json.Unmarshal([]byte(val), &msg) != nil {
		return
	}
	key := "nk:order:" + msg.OrderID
	o, err := a.kv.HGetAll(key)
	if err != nil || len(o) == 0 || o["status"] == "PAID" || msg.Status != "PAID" {
		return // idempoten: callback ganda atau order tidak dikenal diabaikan
	}
	now := time.Now()
	// Klaim atomik: hanya satu worker yang boleh mencatat pembayaran order ini.
	if won, err := a.kv.HSetNX(key, "paid_at", now.Format(time.RFC3339)); err != nil || !won {
		return
	}
	total, _ := strconv.ParseInt(o["total"], 10, 64)
	if err := a.kv.HSet(key, map[string]string{"status": "PAID", "paid_by": a.pod}, 3600); err != nil {
		log.Printf("payment: %v", err)
		return
	}
	_ = a.recordPayment(msg.OrderID, o["outlet"], total, now)
	burnCPU(a.workerCpuMs)
	_ = a.kv.IncrBy(keyReceipts, 1, 0)
}
