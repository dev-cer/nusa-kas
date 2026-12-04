package main

// Klien Redis minimal (protokol RESP) tanpa dependensi eksternal.

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"time"
)

type redisError string

func (e redisError) Error() string { return string(e) }

type rconn struct {
	c net.Conn
	r *bufio.Reader
}

type redisClient struct {
	addr    string
	pool    chan *rconn
	timeout time.Duration
}

func newRedis(addr string, size int) *redisClient {
	return &redisClient{addr: addr, pool: make(chan *rconn, size), timeout: 3 * time.Second}
}

func (rc *redisClient) get() (*rconn, error) {
	select {
	case c := <-rc.pool:
		return c, nil
	default:
		c, err := net.DialTimeout("tcp", rc.addr, rc.timeout)
		if err != nil {
			return nil, err
		}
		return &rconn{c: c, r: bufio.NewReader(c)}, nil
	}
}

func (rc *redisClient) put(c *rconn) {
	select {
	case rc.pool <- c:
	default:
		c.c.Close()
	}
}

func (rc *redisClient) Do(args ...interface{}) (interface{}, error) {
	return rc.do(rc.timeout, args...)
}

// do menjalankan perintah; kalau koneksi dari pool ternyata sudah putus (misalnya Redis baru
// di-restart), dicoba sekali lagi dengan koneksi baru.
func (rc *redisClient) do(timeout time.Duration, args ...interface{}) (interface{}, error) {
	reply, err := rc.doOnce(timeout, args...)
	var re redisError
	if err != nil && !errors.As(err, &re) {
		reply, err = rc.doOnce(timeout, args...)
	}
	return reply, err
}

func (rc *redisClient) doOnce(timeout time.Duration, args ...interface{}) (interface{}, error) {
	c, err := rc.get()
	if err != nil {
		return nil, err
	}
	_ = c.c.SetDeadline(time.Now().Add(timeout))
	if err := writeCmd(c.c, args); err != nil {
		c.c.Close()
		return nil, err
	}
	reply, err := readReply(c.r)
	if err != nil {
		var re redisError
		if errors.As(err, &re) {
			rc.put(c)
		} else {
			c.c.Close()
		}
		return nil, err
	}
	rc.put(c)
	return reply, nil
}

func writeCmd(w io.Writer, args []interface{}) error {
	buf := make([]byte, 0, 128)
	buf = append(buf, '*')
	buf = strconv.AppendInt(buf, int64(len(args)), 10)
	buf = append(buf, '\r', '\n')
	for _, a := range args {
		s := fmt.Sprint(a)
		buf = append(buf, '$')
		buf = strconv.AppendInt(buf, int64(len(s)), 10)
		buf = append(buf, '\r', '\n')
		buf = append(buf, s...)
		buf = append(buf, '\r', '\n')
	}
	_, err := w.Write(buf)
	return err
}

func readLine(r *bufio.Reader) (string, error) {
	line, err := r.ReadString('\n')
	if err != nil {
		return "", err
	}
	if len(line) < 2 {
		return "", errors.New("redis: baris tidak valid")
	}
	return line[:len(line)-2], nil
}

func readReply(r *bufio.Reader) (interface{}, error) {
	line, err := readLine(r)
	if err != nil {
		return nil, err
	}
	if len(line) == 0 {
		return nil, errors.New("redis: balasan kosong")
	}
	switch line[0] {
	case '+':
		return line[1:], nil
	case '-':
		return nil, redisError(line[1:])
	case ':':
		return strconv.ParseInt(line[1:], 10, 64)
	case '$':
		n, err := strconv.Atoi(line[1:])
		if err != nil {
			return nil, err
		}
		if n < 0 {
			return nil, nil
		}
		b := make([]byte, n+2)
		if _, err := io.ReadFull(r, b); err != nil {
			return nil, err
		}
		return string(b[:n]), nil
	case '*':
		n, err := strconv.Atoi(line[1:])
		if err != nil {
			return nil, err
		}
		if n < 0 {
			return nil, nil
		}
		out := make([]interface{}, n)
		for i := 0; i < n; i++ {
			if out[i], err = readReply(r); err != nil {
				return nil, err
			}
		}
		return out, nil
	}
	return nil, fmt.Errorf("redis: tipe balasan tidak dikenal %q", line[0])
}

func asInt(v interface{}) int64 {
	switch t := v.(type) {
	case int64:
		return t
	case string:
		n, _ := strconv.ParseInt(t, 10, 64)
		return n
	}
	return 0
}

func asString(v interface{}) string {
	switch t := v.(type) {
	case string:
		return t
	case int64:
		return strconv.FormatInt(t, 10)
	}
	return ""
}

func asArray(v interface{}) []interface{} {
	a, _ := v.([]interface{})
	return a
}
