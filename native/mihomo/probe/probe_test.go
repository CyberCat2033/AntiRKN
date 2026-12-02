package probe

import (
	"context"
	"crypto/x509"
	"encoding/json"
	"errors"
	"golang.org/x/net/dns/dnsmessage"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strconv"
	"sync/atomic"
	"testing"
	"time"
)

func targets(t *testing.T, corrupt bool) (Targets, *atomic.Int32) {
	t.Helper()
	count := &atomic.Int32{}
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { count.Add(1); w.WriteHeader(http.StatusNoContent) }))
	t.Cleanup(server.Close)
	roots := x509.NewCertPool()
	roots.AddCert(server.Certificate())
	udp, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { udp.Close() })
	go func() {
		for {
			data := make([]byte, 512)
			n, peer, err := udp.ReadFrom(data)
			if err != nil {
				return
			}
			var question dnsmessage.Message
			if question.Unpack(data[:n]) != nil {
				continue
			}
			question.Response = true
			question.RecursionAvailable = true
			question.Answers = []dnsmessage.Resource{{Header: dnsmessage.ResourceHeader{Name: question.Questions[0].Name, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET}, Body: &dnsmessage.AResource{A: [4]byte{192, 0, 2, 1}}}}
			response, _ := question.Pack()
			if corrupt {
				response = response[:12]
			}
			udp.WriteTo(response, peer)
		}
	}()
	return Targets{HTTPS: []string{server.URL}, DNS: []netip.AddrPort{udp.LocalAddr().(*net.UDPAddr).AddrPort()}, RootCAs: roots}, count
}

func TestControlsAndUDPValidation(t *testing.T) {
	for _, corrupt := range []bool{false, true} {
		target, _ := targets(t, corrupt)
		result := Execute(context.Background(), Request{Mode: "control", YAML: "{}", UDP: true}, target)
		if !result.TCP || !result.UDPTested || result.UDP == corrupt {
			t.Fatalf("unexpected result: %#v", result)
		}
		if (result.Status == "success") == corrupt {
			t.Fatal("malformed UDP cannot be a success")
		}
	}
}
func TestEveryAdapterRefusesDirectFallback(t *testing.T) {
	for _, kind := range []string{"vless", "trusttunnel", "wireguard"} {
		t.Run(kind, func(t *testing.T) {
			target, count := targets(t, false)
			fields := map[string]any{"name": "test", "type": kind, "server": "127.0.0.1", "port": 1, "uuid": "00000000-0000-4000-8000-000000000001", "username": "fixture", "password": "fixture-only"}
			if kind == "wireguard" {
				fields["private-key"] = "KioqKioqKioqKioqKioqKioqKioqKioqKioqKioqKio="
				fields["public-key"] = fields["private-key"]
				fields["ip"] = "10.42.0.2"
			}
			data, _ := json.Marshal(fields)
			ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
			defer cancel()
			result := Execute(ctx, Request{Mode: "probe", YAML: string(data)}, target)
			if result.TCP || result.Status == "success" || count.Load() != 0 {
				t.Fatal("proxy failure reached direct destination")
			}
		})
	}
}
func TestUnsupportedChainAndDirectAreNotTested(t *testing.T) {
	for _, source := range []string{`{"type":"direct","name":"test"}`, `{"type":"vless","dialer-proxy":"parent"}`} {
		result := Execute(context.Background(), Request{Mode: "probe", YAML: source}, PublicTargets)
		if result.Status != "not_tested" {
			t.Fatal("unsupported route")
		}
	}
}

func TestExistingXHTTPNumericRangesAreAccepted(t *testing.T) {
	// 3x-ui emits single-valued XHTTP ranges as JSON integers. They must
	// reach Mihomo like YAML integers, never as exponent strings ("3E+00").
	for _, options := range []string{
		`{"x-padding-bytes":100,"sc-max-each-post-bytes":1000000,"sc-min-posts-interval-ms":30,"reuse-settings":{"max-concurrency":0,"max-connections":3,"h-max-request-times":600}}`,
		`{"x-padding-bytes":"100","sc-max-each-post-bytes":"1000000","sc-min-posts-interval-ms":"30","reuse-settings":{"max-concurrency":"0","max-connections":"3","h-max-request-times":"600"}}`,
	} {
		source := `{"name":"fixture","type":"vless","server":"127.0.0.1","port":1,"uuid":"00000000-0000-4000-8000-000000000001","network":"xhttp","xhttp-opts":` + options + `}`
		result := Execute(context.Background(), Request{Mode: "probe", YAML: source}, Targets{})
		if result.Code != "connection_failed" {
			t.Fatalf("valid XHTTP options rejected before any network attempt: %s", result.Code)
		}
	}
}

func TestFailureCodeNeverExposesRawErrors(t *testing.T) {
	for _, item := range []struct{ input, expected string }{
		{"REALITY authentication failed at secret.example", "reality_auth"},
		{"xhttp packet-up bad status", "xhttp"},
		{"tls: failed to verify certificate: x509: certificate is valid for secret.example", "certificate"},
		{"tls: first record does not look like a TLS handshake", "tls_record"},
		{"remote error: tls: handshake failure", "tls_remote"},
		{"read tcp 192.0.2.1: unexpected EOF", "eof"},
		{"tls: handshake failed", "tls"},
		{"context deadline exceeded", "timeout"},
		{"dial tcp 192.0.2.1: connection refused", "dial"},
		{"unexpected VLESS response version", "vless"},
		{"private raw error with credentials", "transport"},
	} {
		if actual := failureCode(errors.New(item.input)); actual != item.expected {
			t.Fatalf("%q: got %q", item.input, actual)
		}
	}
}

func TestUseInterfaceRejectsUnsafeNames(t *testing.T) {
	for _, name := range []string{"", "wlan0;rm", "a/b", "abcdefghijklmnop", "eth 0"} {
		if UseInterface(name) {
			t.Fatalf("accepted %q", name)
		}
	}
}

// A failed proxy reports whether the server address itself answers, so the
// app can tell a blocked address from wrong settings.
func TestFailedProxyReportsServerAddress(t *testing.T) {
	target, _ := targets(t, false)
	open, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer open.Close()
	go func() {
		for {
			c, err := open.Accept()
			if err != nil {
				return
			}
			c.Close()
		}
	}()
	closed, _ := net.Listen("tcp", "127.0.0.1:0")
	closedPort := closed.Addr().(*net.TCPAddr).Port
	closed.Close()
	for port, want := range map[int]string{open.Addr().(*net.TCPAddr).Port: "reachable", closedPort: "refused"} {
		data, _ := json.Marshal(map[string]any{"name": "test", "type": "vless", "server": "127.0.0.1", "port": port, "uuid": "00000000-0000-4000-8000-000000000001"})
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		result := Execute(ctx, Request{Mode: "probe", YAML: string(data), UDP: true}, target)
		cancel()
		if result.Status != "failed" || result.Endpoint != want {
			t.Fatalf("port %d: %#v", port, result)
		}
	}
}

func TestTransferCheckNeedsTheWholeDownload(t *testing.T) {
	for _, tc := range []struct {
		name    string
		size    int
		cut     bool
		status  string
		code    string
		counted int64
	}{
		{"whole", DownloadBytes, false, "success", "connected", DownloadBytes},
		{"cut after 20 KB", 20000, true, "failed", "transfer_cut", 20000},
		{"more than asked", 2 * DownloadBytes, false, "failed", "transfer_cut", DownloadBytes + 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			target, _ := targets(t, false)
			server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if tc.cut {
					w.Header().Set("Content-Length", strconv.Itoa(DownloadBytes))
				}
				w.WriteHeader(http.StatusOK)
				_, _ = w.Write(make([]byte, tc.size))
				if tc.cut {
					conn, _, err := http.NewResponseController(w).Hijack()
					if err == nil {
						conn.Close()
					}
				}
			}))
			t.Cleanup(server.Close)
			target.RootCAs.AddCert(server.Certificate())
			target.Download = server.URL + "/__down"
			result := Execute(context.Background(), Request{Mode: "control", YAML: "{}", Download: true}, target)
			if result.Status != tc.status || result.Code != tc.code || result.Downloaded != tc.counted {
				t.Fatalf("unexpected result: %#v", result)
			}
			if tc.status == "failed" && result.Failure != "transfer" {
				t.Fatalf("failure: %q", result.Failure)
			}
		})
	}
	target, _ := targets(t, false)
	target.Download = "https://127.0.0.1:1/never"
	if result := Execute(context.Background(), Request{Mode: "control", YAML: "{}"}, target); result.Status != "success" || result.Downloaded != 0 {
		t.Fatalf("a check without Download must not transfer: %#v", result)
	}
}

// silent accepts TCP and UDP but never answers, like a target cut in transit.
func silent(t *testing.T) (string, netip.AddrPort) {
	t.Helper()
	tcp, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { tcp.Close() })
	go func() {
		for {
			c, err := tcp.Accept()
			if err != nil {
				return
			}
			t.Cleanup(func() { c.Close() })
		}
	}()
	udp, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { udp.Close() })
	return "https://" + tcp.Addr().String() + "/generate_204", udp.LocalAddr().(*net.UDPAddr).AddrPort()
}

// One silent target must not delay the step: targets race, first success wins.
func TestSilentTargetDoesNotDelayTheCheck(t *testing.T) {
	target, _ := targets(t, false)
	https, dns := silent(t)
	target.HTTPS = append([]string{https}, target.HTTPS...)
	target.DNS = append([]netip.AddrPort{dns}, target.DNS...)
	started := time.Now()
	result := Execute(context.Background(), Request{Mode: "control", YAML: "{}", UDP: true}, target)
	if result.Status != "success" || !result.TCP || !result.UDP || result.Failure != "" {
		t.Fatalf("unexpected result: %#v", result)
	}
	if elapsed := time.Since(started); elapsed > 1500*time.Millisecond {
		t.Fatalf("a silent target held the check for %v", elapsed)
	}
	https2, _ := silent(t)
	target.HTTPS = []string{https2, https2 + "?second"}
	ctx, cancel := context.WithTimeout(context.Background(), 13*time.Second)
	defer cancel()
	started = time.Now()
	if result := Execute(ctx, Request{Mode: "control", YAML: "{}"}, target); result.Status != "failed" || result.Failure != "timeout" {
		t.Fatalf("every target silent: %#v", result)
	}
	if elapsed := time.Since(started); elapsed > httpsTimeout+time.Second {
		t.Fatalf("silent targets were checked one after another: %v", elapsed)
	}
}

// A stalled transfer with UDP must end as a failure before the deadline of the
// worker instead of turning the whole check into not_tested/timeout.
func TestStalledTransferEndsBeforeTheDeadline(t *testing.T) {
	target, _ := targets(t, false)
	release := make(chan struct{})
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", strconv.Itoa(DownloadBytes))
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(make([]byte, 20000))
		w.(http.Flusher).Flush()
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}))
	t.Cleanup(server.Close)
	t.Cleanup(func() { close(release) })
	target.RootCAs.AddCert(server.Certificate())
	target.Download = server.URL + "/__down"
	budget := 5 * time.Second
	ctx, cancel := context.WithTimeout(context.Background(), budget)
	defer cancel()
	started := time.Now()
	result := Execute(ctx, Request{Mode: "control", YAML: "{}", UDP: true, Download: true}, target)
	if result.Status != "failed" || result.Code != "transfer_cut" || result.Failure != "transfer" || !result.UDP || result.Downloaded != 20000 {
		t.Fatalf("unexpected result: %#v", result)
	}
	if elapsed := time.Since(started); elapsed > budget-stepMargin/2 {
		t.Fatalf("the check used the whole budget: %v", elapsed)
	}
}
