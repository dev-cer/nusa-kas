package main

import (
	"sort"
	"strconv"
	"sync"
	"time"
)

type ZItem struct {
	Member string  `json:"member"`
	Score  float64 `json:"score"`
}

// KV adalah operasi penyimpanan yang dipakai NusaKas.
// Implementasi: Redis (dipakai di Kubernetes) dan memori (untuk coba lokal).
type KV interface {
	Ping() error
	IncrBy(key string, n int64, ttl int) error
	MGetInt(keys []string) ([]int64, error)
	HSet(key string, fields map[string]string, ttl int) error
	HGetAll(key string) (map[string]string, error)
	HIncrBy(key, field string, n int64) error
	HSetNX(key, field, val string) (bool, error)
	LPush(key, val string) error
	LPushTrim(key, val string, max int) error
	LRange(key string, n int) ([]string, error)
	LLen(key string) (int64, error)
	BRPop(timeout time.Duration, keys ...string) (string, string, bool, error)
	ZIncrBy(key, member string, n float64) error
	ZAdd(key, member string, score float64) error
	ZRemBelow(key string, max float64) error
	ZTop(key string, n int) ([]ZItem, error)
	ZAll(key string) ([]ZItem, error)
}

// ---------- Redis ----------

type redisKV struct{ c *redisClient }

func (k *redisKV) Ping() error { _, err := k.c.Do("PING"); return err }

func (k *redisKV) IncrBy(key string, n int64, ttl int) error {
	if _, err := k.c.Do("INCRBY", key, n); err != nil {
		return err
	}
	if ttl > 0 {
		_, err := k.c.Do("EXPIRE", key, ttl)
		return err
	}
	return nil
}

func (k *redisKV) MGetInt(keys []string) ([]int64, error) {
	args := []interface{}{"MGET"}
	for _, s := range keys {
		args = append(args, s)
	}
	v, err := k.c.Do(args...)
	if err != nil {
		return nil, err
	}
	out := make([]int64, len(keys))
	for i, x := range asArray(v) {
		if i < len(out) {
			out[i] = asInt(x)
		}
	}
	return out, nil
}

func (k *redisKV) HSet(key string, fields map[string]string, ttl int) error {
	args := []interface{}{"HSET", key}
	for f, v := range fields {
		args = append(args, f, v)
	}
	if _, err := k.c.Do(args...); err != nil {
		return err
	}
	if ttl > 0 {
		_, err := k.c.Do("EXPIRE", key, ttl)
		return err
	}
	return nil
}

func (k *redisKV) HGetAll(key string) (map[string]string, error) {
	v, err := k.c.Do("HGETALL", key)
	if err != nil {
		return nil, err
	}
	a := asArray(v)
	out := map[string]string{}
	for i := 0; i+1 < len(a); i += 2 {
		out[asString(a[i])] = asString(a[i+1])
	}
	return out, nil
}

func (k *redisKV) HIncrBy(key, field string, n int64) error {
	_, err := k.c.Do("HINCRBY", key, field, n)
	return err
}

func (k *redisKV) HSetNX(key, field, val string) (bool, error) {
	v, err := k.c.Do("HSETNX", key, field, val)
	return asInt(v) == 1, err
}

func (k *redisKV) LPush(key, val string) error { _, err := k.c.Do("LPUSH", key, val); return err }

func (k *redisKV) LPushTrim(key, val string, max int) error {
	if _, err := k.c.Do("LPUSH", key, val); err != nil {
		return err
	}
	_, err := k.c.Do("LTRIM", key, 0, max-1)
	return err
}

func (k *redisKV) LRange(key string, n int) ([]string, error) {
	v, err := k.c.Do("LRANGE", key, 0, n-1)
	if err != nil {
		return nil, err
	}
	var out []string
	for _, x := range asArray(v) {
		out = append(out, asString(x))
	}
	return out, nil
}

func (k *redisKV) LLen(key string) (int64, error) {
	v, err := k.c.Do("LLEN", key)
	return asInt(v), err
}

func (k *redisKV) BRPop(timeout time.Duration, keys ...string) (string, string, bool, error) {
	args := []interface{}{"BRPOP"}
	for _, s := range keys {
		args = append(args, s)
	}
	args = append(args, int(timeout.Seconds()))
	v, err := k.c.do(timeout+3*time.Second, args...)
	if err != nil {
		return "", "", false, err
	}
	a := asArray(v)
	if len(a) != 2 {
		return "", "", false, nil
	}
	return asString(a[0]), asString(a[1]), true, nil
}

func (k *redisKV) ZIncrBy(key, member string, n float64) error {
	_, err := k.c.Do("ZINCRBY", key, n, member)
	return err
}

func (k *redisKV) ZAdd(key, member string, score float64) error {
	_, err := k.c.Do("ZADD", key, strconv.FormatFloat(score, 'f', -1, 64), member)
	return err
}

func (k *redisKV) ZRemBelow(key string, max float64) error {
	_, err := k.c.Do("ZREMRANGEBYSCORE", key, "-inf", strconv.FormatFloat(max, 'f', -1, 64))
	return err
}

func zitems(v interface{}) []ZItem {
	a := asArray(v)
	var out []ZItem
	for i := 0; i+1 < len(a); i += 2 {
		s, _ := strconv.ParseFloat(asString(a[i+1]), 64)
		out = append(out, ZItem{Member: asString(a[i]), Score: s})
	}
	return out
}

func (k *redisKV) ZTop(key string, n int) ([]ZItem, error) {
	v, err := k.c.Do("ZREVRANGE", key, 0, n-1, "WITHSCORES")
	return zitems(v), err
}

func (k *redisKV) ZAll(key string) ([]ZItem, error) {
	v, err := k.c.Do("ZRANGE", key, 0, -1, "WITHSCORES")
	return zitems(v), err
}

// ---------- Memori (mode lokal, satu proses) ----------

type memKV struct {
	mu    sync.Mutex
	ints  map[string]int64
	hash  map[string]map[string]string
	lists map[string][]string
	zsets map[string]map[string]float64
}

func newMemKV() *memKV {
	return &memKV{ints: map[string]int64{}, hash: map[string]map[string]string{},
		lists: map[string][]string{}, zsets: map[string]map[string]float64{}}
}

func (m *memKV) Ping() error { return nil }

func (m *memKV) IncrBy(key string, n int64, _ int) error {
	m.mu.Lock()
	m.ints[key] += n
	m.mu.Unlock()
	return nil
}

func (m *memKV) MGetInt(keys []string) ([]int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]int64, len(keys))
	for i, k := range keys {
		out[i] = m.ints[k]
	}
	return out, nil
}

func (m *memKV) HSet(key string, f map[string]string, _ int) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	h := m.hash[key]
	if h == nil {
		h = map[string]string{}
		m.hash[key] = h
	}
	for a, b := range f {
		h[a] = b
	}
	return nil
}

func (m *memKV) HGetAll(key string) (map[string]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := map[string]string{}
	for a, b := range m.hash[key] {
		out[a] = b
	}
	return out, nil
}

func (m *memKV) HIncrBy(key, field string, n int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	h := m.hash[key]
	if h == nil {
		h = map[string]string{}
		m.hash[key] = h
	}
	cur, _ := strconv.ParseInt(h[field], 10, 64)
	h[field] = strconv.FormatInt(cur+n, 10)
	return nil
}

func (m *memKV) HSetNX(key, field, val string) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	h := m.hash[key]
	if h == nil {
		h = map[string]string{}
		m.hash[key] = h
	}
	if _, ok := h[field]; ok {
		return false, nil
	}
	h[field] = val
	return true, nil
}

func (m *memKV) LPush(key, val string) error {
	m.mu.Lock()
	m.lists[key] = append([]string{val}, m.lists[key]...)
	m.mu.Unlock()
	return nil
}

func (m *memKV) LPushTrim(key, val string, max int) error {
	m.mu.Lock()
	l := append([]string{val}, m.lists[key]...)
	if len(l) > max {
		l = l[:max]
	}
	m.lists[key] = l
	m.mu.Unlock()
	return nil
}

func (m *memKV) LRange(key string, n int) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.lists[key]
	if len(l) > n {
		l = l[:n]
	}
	return append([]string(nil), l...), nil
}

func (m *memKV) LLen(key string) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return int64(len(m.lists[key])), nil
}

func (m *memKV) BRPop(timeout time.Duration, keys ...string) (string, string, bool, error) {
	deadline := time.Now().Add(timeout)
	for {
		m.mu.Lock()
		for _, k := range keys {
			if l := m.lists[k]; len(l) > 0 {
				v := l[len(l)-1]
				m.lists[k] = l[:len(l)-1]
				m.mu.Unlock()
				return k, v, true, nil
			}
		}
		m.mu.Unlock()
		if time.Now().After(deadline) {
			return "", "", false, nil
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func (m *memKV) zset(key string) map[string]float64 {
	z := m.zsets[key]
	if z == nil {
		z = map[string]float64{}
		m.zsets[key] = z
	}
	return z
}

func (m *memKV) ZIncrBy(key, member string, n float64) error {
	m.mu.Lock()
	m.zset(key)[member] += n
	m.mu.Unlock()
	return nil
}

func (m *memKV) ZAdd(key, member string, score float64) error {
	m.mu.Lock()
	m.zset(key)[member] = score
	m.mu.Unlock()
	return nil
}

func (m *memKV) ZRemBelow(key string, max float64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	for k, v := range m.zset(key) {
		if v <= max {
			delete(m.zsets[key], k)
		}
	}
	return nil
}

func (m *memKV) sorted(key string, desc bool) []ZItem {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []ZItem
	for k, v := range m.zsets[key] {
		out = append(out, ZItem{k, v})
	}
	sort.Slice(out, func(i, j int) bool {
		if desc {
			return out[i].Score > out[j].Score
		}
		return out[i].Score < out[j].Score
	})
	return out
}

func (m *memKV) ZTop(key string, n int) ([]ZItem, error) {
	l := m.sorted(key, true)
	if len(l) > n {
		l = l[:n]
	}
	return l, nil
}

func (m *memKV) ZAll(key string) ([]ZItem, error) { return m.sorted(key, false), nil }
