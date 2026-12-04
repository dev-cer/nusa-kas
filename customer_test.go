package main

import "testing"

func TestCustomerView(t *testing.T) {
	cases := []struct{ ok, slow, failed, aband, succ, slowS int64 }{
		{5967, 2396, 150, 0, 5817, 2246}, // semua yang gagal sempat diselesaikan server
		{100, 10, 20, 20, 100, 10},       // semua yang gagal tidak disimpan server
		{10, 2, 50, 0, 0, 0},             // tidak boleh negatif
		{100, 0, 0, 0, 100, 0},
	}
	for _, c := range cases {
		s, sl := customerView(c.ok, c.slow, c.failed, c.aband)
		if s != c.succ || sl != c.slowS {
			t.Errorf("customerView(%d,%d,%d,%d) = %d,%d; ingin %d,%d", c.ok, c.slow, c.failed, c.aband, s, sl, c.succ, c.slowS)
		}
	}
}
