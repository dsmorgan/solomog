// Sliding-session ext_proc server for kgateway (Envoy ext_proc v3).
//
// Per request stream it sees two messages, headers only:
//
//	request headers   read the session cookie; in "hash" mode, mint one if it's missing
//	                  or malformed and put it in the request so the hash policy sees it
//	response headers  send Set-Cookie again with a full Max-Age, so the TTL slides
//
// Modes (env MODE):
//
//	hash      the cookie is a random ID that a Maglev or ring hash policy keys on
//	stateful  the cookie is Envoy's own (HTTPRoute sessionPersistence): never minted here,
//	          only renewed, and never over a newer one that Envoy set in this response
//
// It keeps no state between requests, so replicas are interchangeable. A cookie it can't parse
// is treated as absent: one bad client can't block or crash anything.
package main

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"strconv"
	"strings"

	core "github.com/envoyproxy/go-control-plane/envoy/config/core/v3"
	extproc "github.com/envoyproxy/go-control-plane/envoy/service/ext_proc/v3"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/health"
	healthpb "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/status"
)

const maxValue = 256 // longer cookie values are treated as malformed

type server struct {
	extproc.UnimplementedExternalProcessorServer
	name     string
	attrs    string // "; Path=/; Max-Age=1020; HttpOnly..."
	stateful bool
}

func value(h *core.HeaderValue) string {
	if len(h.RawValue) > 0 {
		return string(h.RawValue)
	}
	return h.Value
}

// valid reports whether v is safe to echo into Set-Cookie: hex, base64, or base64url characters.
func valid(v string) bool {
	if v == "" || len(v) > maxValue {
		return false
	}
	for i := 0; i < len(v); i++ {
		c := v[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("+/=-_", c) >= 0) {
			return false
		}
	}
	return true
}

// session returns the session cookie's value ("" if absent or malformed) and the Cookie header
// without it.
func (s *server) session(headers *core.HeaderMap) (id, rest string) {
	var others []string
	for _, h := range headers.GetHeaders() {
		if h.Key != "cookie" {
			continue
		}
		for _, part := range strings.Split(value(h), ";") {
			part = strings.TrimSpace(part)
			if part == "" {
				continue
			}
			if k, v, ok := strings.Cut(part, "="); ok && k == s.name {
				v = strings.Trim(v, `"`)
				if id == "" && valid(v) {
					id = v
				}
				continue
			}
			others = append(others, part)
		}
	}
	return id, strings.Join(others, "; ")
}

func set(key, val string, action core.HeaderValueOption_HeaderAppendAction) *extproc.CommonResponse {
	return &extproc.CommonResponse{HeaderMutation: &extproc.HeaderMutation{SetHeaders: []*core.HeaderValueOption{{
		Header: &core.HeaderValue{Key: key, RawValue: []byte(val)}, AppendAction: action,
	}}}}
}

func (s *server) request(h *core.HeaderMap) (string, *extproc.CommonResponse) {
	id, rest := s.session(h)
	if id != "" || s.stateful {
		return id, nil
	}
	var b [16]byte
	rand.Read(b[:])
	id = hex.EncodeToString(b[:])
	cookie := s.name + "=" + id
	if rest != "" {
		cookie = rest + "; " + cookie
	}
	return id, set("cookie", cookie, core.HeaderValueOption_OVERWRITE_IF_EXISTS_OR_ADD)
}

func (s *server) response(id string, h *core.HeaderMap) *extproc.CommonResponse {
	if id == "" {
		return nil
	}
	for _, x := range h.GetHeaders() {
		if x.Key == "set-cookie" && strings.HasPrefix(value(x), s.name+"=") {
			return nil // the app or Envoy set a newer one
		}
	}
	return set("set-cookie", s.name+"="+id+s.attrs, core.HeaderValueOption_APPEND_IF_EXISTS_OR_ADD)
}

func (s *server) Process(stream extproc.ExternalProcessor_ProcessServer) error {
	var id string
	for {
		req, err := stream.Recv()
		if err == io.EOF || status.Code(err) == codes.Canceled {
			return nil
		}
		if err != nil {
			return err
		}
		var out *extproc.ProcessingResponse
		switch r := req.Request.(type) {
		case *extproc.ProcessingRequest_RequestHeaders:
			var c *extproc.CommonResponse
			id, c = s.request(r.RequestHeaders.GetHeaders())
			out = &extproc.ProcessingResponse{Response: &extproc.ProcessingResponse_RequestHeaders{RequestHeaders: &extproc.HeadersResponse{Response: c}}}
		case *extproc.ProcessingRequest_ResponseHeaders:
			c := s.response(id, r.ResponseHeaders.GetHeaders())
			out = &extproc.ProcessingResponse{Response: &extproc.ProcessingResponse_ResponseHeaders{ResponseHeaders: &extproc.HeadersResponse{Response: c}}}
		default:
			return status.Errorf(codes.InvalidArgument, "unexpected message %T: set body and trailer modes to NONE and SKIP", r)
		}
		if err := stream.Send(out); err != nil {
			return err
		}
	}
}

func env(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}

func newServer(name, mode, ttl, extra string) (*server, error) {
	if n, err := strconv.Atoi(ttl); err != nil || n <= 0 {
		return nil, fmt.Errorf("TTL_SECONDS %q: want a positive number", ttl)
	}
	if mode != "hash" && mode != "stateful" {
		return nil, fmt.Errorf("MODE %q: want hash or stateful", mode)
	}
	return &server{name: name, attrs: "; Path=/; Max-Age=" + ttl + extra, stateful: mode == "stateful"}, nil
}

func main() {
	s, err := newServer(env("COOKIE_NAME", "session"), env("MODE", "hash"), env("TTL_SECONDS", "1020"), env("COOKIE_ATTRIBUTES", "; HttpOnly"))
	if err != nil {
		log.Fatal(err)
	}
	lis, err := net.Listen("tcp", ":9000")
	if err != nil {
		log.Fatal(err)
	}
	g := grpc.NewServer()
	extproc.RegisterExternalProcessorServer(g, s)
	healthpb.RegisterHealthServer(g, health.NewServer())
	log.Printf("sliding-session ext_proc on :9000 cookie=%s stateful=%v%s", s.name, s.stateful, s.attrs)
	log.Fatal(g.Serve(lis))
}
