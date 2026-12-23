package main

import (
	"strings"
	"testing"

	core "github.com/envoyproxy/go-control-plane/envoy/config/core/v3"
)

func hm(kv ...string) *core.HeaderMap {
	m := &core.HeaderMap{}
	for i := 0; i < len(kv); i += 2 {
		m.Headers = append(m.Headers, &core.HeaderValue{Key: kv[i], RawValue: []byte(kv[i+1])})
	}
	return m
}

func TestHashMode(t *testing.T) {
	s, err := newServer("sid", "hash", "1020", "; HttpOnly")
	if err != nil {
		t.Fatal(err)
	}
	if id, c := s.request(hm("cookie", "a=1; sid=abc123; b=2")); id != "abc123" || c != nil {
		t.Fatalf("valid cookie: id=%q mutation=%v", id, c)
	}
	if id, _ := s.request(hm("cookie", "a=1", "cookie", "sid=abc123")); id != "abc123" {
		t.Fatalf("split Cookie headers: id=%q", id)
	}
	for _, bad := range []string{"", "sid=", "sid", "sid=a\r\nx: y", "sid=" + strings.Repeat("a", 5000), "sid=\x00\xff", ";;;=;sid=%%%", "xsid=abc"} {
		id, c := s.request(hm("cookie", bad))
		if len(id) != 32 || c == nil {
			t.Fatalf("cookie %q: id=%q, want a minted one", bad, id)
		}
	}
	_, c := s.request(hm("cookie", "a=1; sid=%; b=2"))
	got := string(c.HeaderMutation.SetHeaders[0].Header.RawValue)
	if !strings.HasPrefix(got, "a=1; b=2; sid=") {
		t.Fatalf("other cookies not kept: %q", got)
	}
	r := s.response("abc", hm("set-cookie", "app=1"))
	if v := string(r.HeaderMutation.SetHeaders[0].Header.RawValue); v != "sid=abc; Path=/; Max-Age=1020; HttpOnly" {
		t.Fatalf("Set-Cookie: %q", v)
	}
	if s.response("abc", hm("set-cookie", "sid=new")) != nil {
		t.Fatal("overwrote a newer cookie")
	}
}

func TestStatefulNeverMints(t *testing.T) {
	s, _ := newServer("sid", "stateful", "1020", "")
	if id, c := s.request(hm()); id != "" || c != nil {
		t.Fatalf("minted %q", id)
	}
	if s.response("", hm()) != nil {
		t.Fatal("Set-Cookie with no session")
	}
}
