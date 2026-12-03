// Package probe tests one explicit outbound without applying a client config.
package probe

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"golang.org/x/net/dns/dnsmessage"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
	mdns "github.com/metacubex/mihomo/dns"
)

type Request struct {
	Mode string `json:"mode"`
	YAML string `json:"yaml"`
	UDP  bool   `json:"udp"`
	// Interface is the device's physical interface while its VPN is on. Every
	// outbound socket and DNS query of this worker then bypasses that VPN, so
	// the result describes the device's own network.
	Interface string `json:"interface,omitempty"`
	// Download also fetches DownloadBytes through the proxy: some networks cut
	// connections to hosting ranges after 16-20 KB, which a short check misses.
	Download bool `json:"download,omitempty"`
}

// DownloadBytes is the size of the transfer check (FR-SNI).
const DownloadBytes = 100 * 1024

type Result struct {
	Status       string `json:"status"`
	Code         string `json:"code"`
	Hash         string `json:"hash"`
	TCP          bool   `json:"tcp"`
	UDP          bool   `json:"udp"`
	UDPTested    bool   `json:"udpTested"`
	Milliseconds int64  `json:"milliseconds"`
	Version      string `json:"version"`
	Revision     string `json:"revision"`
	Failure      string `json:"failure,omitempty"`
	// Endpoint is a plain TCP check of the server address after a failed
	// connection: reachable, refused, timeout, unreachable or unresolved.
	Endpoint string `json:"endpoint,omitempty"`
	// Downloaded counts the bytes of the transfer check when it ran.
	Downloaded int64 `json:"downloaded,omitempty"`
}

var interfaceName = regexp.MustCompile(`^[A-Za-z0-9_.:-]{1,15}$`)

// DirectNameservers resolve proxy server names outside the device VPN.
var DirectNameservers = []string{"1.1.1.1:53", "8.8.8.8:53", "9.9.9.9:53"}

// UseInterface binds all dials and DNS of this process to one interface.
func UseInterface(name string) bool {
	if !interfaceName.MatchString(name) {
		return false
	}
	dialer.DefaultInterface.Store(name)
	servers := make([]mdns.NameServer, 0, len(DirectNameservers))
	for _, address := range DirectNameservers {
		servers = append(servers, mdns.NameServer{Net: "udp", Addr: address})
	}
	resolvers := mdns.NewResolver(mdns.Config{Main: servers, Default: servers})
	resolver.DefaultResolver = resolvers.Resolver
	resolver.ProxyServerHostResolver = resolvers.Resolver
	resolver.DirectHostResolver = resolvers.Resolver
	return true
}

type Targets struct {
	HTTPS   []string
	DNS     []netip.AddrPort
	RootCAs *x509.CertPool
	// Download serves exactly DownloadBytes over HTTPS with status 200.
	Download string
}

var PublicTargets = Targets{HTTPS: []string{"https://1.1.1.1/cdn-cgi/trace", "https://www.gstatic.com/generate_204"}, DNS: []netip.AddrPort{netip.MustParseAddrPort("1.1.1.1:53"), netip.MustParseAddrPort("8.8.8.8:53")},
	Download: "https://speed.cloudflare.com/__down?bytes=102400"}

// Execute permits only adapters used by TunHub, never groups or DIRECT fallback.
func Execute(ctx context.Context, request Request, targets Targets) (result Result) {
	hash := sha256.Sum256([]byte(request.YAML))
	result = Result{Status: "not_tested", Code: "unsupported", Hash: hex.EncodeToString(hash[:])}
	if len(request.YAML) > 256*1024 {
		result.Code = "input_limit"
		return
	}
	var proxy C.Proxy
	var fields map[string]any
	if request.Mode != "control" {
		var err error
		fields, err = proxyFields(request.YAML)
		if err != nil {
			result.Code = "invalid_proxy"
			return
		}
		switch fields["type"] {
		case "vless", "wireguard", "trusttunnel":
		default:
			return
		}
		// A standalone test must not silently lose an upstream chain.
		if fields["dialer-proxy"] != nil {
			result.Code = "unsupported_route"
			return
		}
		proxy, err = adapter.ParseProxy(fields)
		if err != nil {
			result.Code = "invalid_proxy"
			return
		}
		defer proxy.Close()
	}
	return run(ctx, request, targets, proxy, fields, result)
}

// run checks one parsed adapter, or the targets directly when proxy is nil.
//
// Through the server every connection counts: a provider that limits new
// connections to a hosting address must not be provoked by the check itself.
// A working check opens one connection for TCP and one for UDP; a failed one
// adds only the plain TCP check of the server address. Targets go one after
// another, and the next one only when the previous target itself answered
// wrong: a network, proxy or timeout failure would only repeat on the server.
// The direct control (proxy nil) never reaches the server, so its targets race.
func run(ctx context.Context, request Request, targets Targets, proxy C.Proxy, fields map[string]any, result Result) Result {
	started := time.Now()
	result.Status = "failed"
	result.Code = "connection_failed"
	udp := request.UDP && (proxy == nil || proxy.SupportUDP())
	parallel := proxy == nil
	reserve := time.Duration(0)
	if udp {
		reserve = dnsTimeout
	}
	transferred := !request.Download
	var failure error
	tried := false
	if request.Download && targets.Download != "" {
		// The transfer is the TCP check: an accepted response is a working
		// connection, and a cut after it a cut transfer, not a second dial.
		// It takes what is left after the UDP step, so a slow network ends as
		// transfer_cut instead of the whole check timing out.
		tried = true
		var n int64
		result.TCP, n, failure = fetch(ctx, proxy, targets.Download, targets.RootCAs, step(ctx, httpsTimeout, reserve), step(ctx, Budget, reserve), func(status int, _ string) bool { return status == http.StatusOK }, DownloadBytes+1)
		result.Downloaded = n
		transferred = result.TCP && failure == nil && n == DownloadBytes
	}
	if !result.TCP && (!tried || isTarget(failure)) {
		result.TCP, failure = attempts(ctx, len(targets.HTTPS), parallel, func(ctx context.Context, i int) error {
			return https(ctx, proxy, targets.HTTPS[i], targets.RootCAs, step(ctx, httpsTimeout, reserve))
		})
	}
	if !result.TCP && failure != nil {
		result.Failure = failureCode(failure)
	}
	result.Milliseconds = time.Since(started).Milliseconds()
	if !result.TCP && proxy != nil && ctx.Err() == nil {
		// Separates "this network does not reach the server address" from a
		// protocol or settings failure; the UDP check cannot add to a failure.
		result.Endpoint = endpoint(ctx, fields, step(ctx, endpointTimeout, 0))
		if ctx.Err() == nil {
			return result
		}
	}
	if result.TCP && !transferred {
		result.Failure = "transfer"
	}
	if udp {
		result.UDPTested = true
		result.UDP, _ = attempts(ctx, len(targets.DNS), parallel, func(ctx context.Context, i int) error {
			return dns(ctx, proxy, targets.DNS[i], step(ctx, dnsTimeout, 0))
		})
		// A cut transfer is the failure; silent UDP after it does not
		// replace the step it stopped at.
		if !result.UDP && result.TCP && result.Failure == "" {
			result.Failure = "udp"
		}
	}
	if result.TCP && (!request.UDP || result.UDP) {
		result.Status = "success"
		result.Code = "connected"
	}
	if result.TCP && !transferred {
		result.Status = "failed"
		result.Code = "transfer_cut"
	}
	if request.UDP && !result.UDPTested {
		result.Status = "not_tested"
		result.Code = "udp_unsupported"
	}
	if ctx.Err() != nil {
		result.Status = "not_tested"
		result.Code = "timeout"
	}
	return result
}

func failureCode(err error) string {
	text := strings.ToLower(err.Error())
	switch {
	case strings.Contains(text, "reality authentication"):
		return "reality_auth"
	case strings.Contains(text, "xhttp") || strings.Contains(text, "packet-up") || strings.Contains(text, "stream-up"):
		return "xhttp"
	case strings.Contains(text, "failed to verify certificate") || strings.Contains(text, "certificate signed by unknown") || strings.Contains(text, "certificate is valid for"):
		return "certificate"
	case strings.Contains(text, "first record does not look like"):
		return "tls_record"
	case strings.Contains(text, "remote error: tls"):
		return "tls_remote"
	case strings.Contains(text, "unexpected eof") || strings.HasSuffix(text, ": eof") || text == "eof":
		return "eof"
	case strings.Contains(text, "certificate") || strings.Contains(text, "tls") || strings.Contains(text, "handshake"):
		return "tls"
	case strings.Contains(text, "deadline") || strings.Contains(text, "timeout") || strings.Contains(text, "context canceled"):
		return "timeout"
	case strings.Contains(text, "refused") || strings.Contains(text, "unreachable") || strings.Contains(text, "no route"):
		return "dial"
	case strings.Contains(text, "vless") || strings.Contains(text, "response version"):
		return "vless"
	default:
		return "transport"
	}
}

// Mihomo's weak decoder converts float64 to exponent strings. XHTTP ranges
// accept decimal integers, so retain integer types across our JSON boundary.
func proxyFields(source string) (map[string]any, error) {
	decoder := json.NewDecoder(strings.NewReader(source))
	decoder.UseNumber()
	var fields map[string]any
	if err := decoder.Decode(&fields); err != nil {
		return nil, err
	}
	if decoder.Decode(new(any)) != io.EOF {
		return nil, errors.New("trailing input")
	}
	var numbers func(any) (any, error)
	numbers = func(value any) (any, error) {
		switch value := value.(type) {
		case json.Number:
			if integer, err := value.Int64(); err == nil {
				return integer, nil
			}
			return value.Float64()
		case map[string]any:
			for key, item := range value {
				converted, err := numbers(item)
				if err != nil {
					return nil, err
				}
				value[key] = converted
			}
		case []any:
			for index, item := range value {
				converted, err := numbers(item)
				if err != nil {
					return nil, err
				}
				value[index] = converted
			}
		}
		return value, nil
	}
	_, err := numbers(fields)
	return fields, err
}

// Budget is what the worker gives Execute. The worst case of a check with UDP
// is HTTPS (or the transfer) + DNS; the transfer takes the rest of the budget
// and ends stepMargin before the deadline with a meaningful result. A slow
// new connection on a mobile network may need several seconds of its own.
const (
	Budget          = 20 * time.Second
	httpsTimeout    = 8 * time.Second
	endpointTimeout = 3 * time.Second
	dnsTimeout      = 5 * time.Second
	stepMargin      = 750 * time.Millisecond
)

// step limits one step to max and to the time left before the deadline of ctx,
// minus the margin and the reserve of later steps.
func step(ctx context.Context, max, reserve time.Duration) time.Duration {
	deadline, ok := ctx.Deadline()
	if !ok {
		return max
	}
	if left := time.Until(deadline) - stepMargin - reserve; left < max {
		return left
	}
	return max
}

// targetError is a failure of the destination itself: the way to it worked,
// but it answered wrong (HTTP status, certificate, DNS reply). Only such a
// failure lets the next destination of a step run through the server.
type targetError struct{ err error }

func (e targetError) Error() string { return e.err.Error() }
func (e targetError) Unwrap() error { return e.err }

func isTarget(err error) bool {
	var target targetError
	return errors.As(err, &target)
}

// attempts runs attempt for the targets of one step and reports whether one
// succeeded, or the last failure. In parallel every target starts at once and
// the first success cancels the rest. Otherwise the targets run one after
// another, and the next one only after a target error (isTarget).
func attempts(parent context.Context, n int, parallel bool, attempt func(context.Context, int) error) (bool, error) {
	if n == 0 {
		return false, nil
	}
	if !parallel {
		var err error
		for i := 0; i < n; i++ {
			if err = attempt(parent, i); err == nil {
				return true, nil
			}
			if !isTarget(err) || parent.Err() != nil {
				break
			}
		}
		return false, err
	}
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	failures := make([]error, n)
	done := make(chan bool, n)
	for i := 0; i < n; i++ {
		go func(i int) {
			failures[i] = attempt(ctx, i)
			done <- failures[i] == nil
		}(i)
	}
	success := false
	for i := 0; i < n; i++ {
		if <-done && !success {
			success = true
			cancel()
		}
	}
	if success {
		return true, nil
	}
	return false, failures[n-1]
}

func https(parent context.Context, proxy C.Proxy, target string, roots *x509.CertPool, timeout time.Duration) error {
	answered, _, err := fetch(parent, proxy, target, roots, timeout, timeout, func(status int, path string) bool {
		return status == http.StatusNoContent || path == "/cdn-cgi/trace" && status == http.StatusOK
	}, 1024)
	if err == nil && !answered {
		err = errors.New("response")
	}
	return err
}

// fetch makes one HTTPS GET through proxy (direct when nil) and reads at most
// limit bytes of its body. The response must come within answer and the body
// within timeout. answered reports a response accept took (by status and
// path): the connection worked, whatever happens to the body. A response
// accept refuses or a certificate the destination fails is a targetError.
func fetch(parent context.Context, proxy C.Proxy, target string, roots *x509.CertPool, answer, timeout time.Duration, accept func(int, string) bool, limit int64) (answered bool, n int64, err error) {
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	u, err := url.Parse(target)
	if err != nil || u.Scheme != "https" || u.User != nil {
		return false, 0, errors.New("target")
	}
	port := u.Port()
	if port == "" {
		port = "443"
	}
	metadata := &C.Metadata{NetWork: C.TCP}
	if err := metadata.SetRemoteAddress(net.JoinHostPort(u.Hostname(), port)); err != nil {
		return false, 0, err
	}
	// A response that does not come in time ends the request like the step.
	late := time.AfterFunc(answer, cancel)
	defer late.Stop()
	var connection net.Conn
	if proxy == nil {
		connection, err = dialer.DialContext(ctx, "tcp4", metadata.RemoteAddress())
	} else {
		connection, err = proxy.DialContext(ctx, metadata)
	}
	if err != nil {
		return false, 0, err
	}
	defer connection.Close()
	// The adapter owns streams for the entire request, so its context must not be
	// the short-lived internal dial context of net/http (also Mihomo URLTest's model).
	transport := &http.Transport{DisableKeepAlives: true, TLSClientConfig: targetTLS(roots, u.Hostname()),
		DialContext: func(context.Context, string, string) (net.Conn, error) { return connection, nil }}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return false, 0, err
	}
	req.Header.Set("User-Agent", "TunHub connectivity check")
	response, err := client.Do(req)
	if err != nil {
		return false, 0, err
	}
	defer response.Body.Close()
	if !late.Stop() {
		// The answer limit fired as the response arrived: the request is gone.
		return false, 0, context.DeadlineExceeded
	}
	if !accept(response.StatusCode, u.Path) {
		return false, 0, targetError{errors.New("response")}
	}
	n, err = io.Copy(io.Discard, io.LimitReader(response.Body, limit))
	return true, n, err
}

// targetTLS verifies the destination like crypto/tls does, but marks its own
// certificate failure as one of the destination (targetError): a certificate
// failure of the adapter's own TLS stays a failure of the connection.
func targetTLS(roots *x509.CertPool, host string) *tls.Config {
	return &tls.Config{ServerName: host, MinVersion: tls.VersionTLS12, InsecureSkipVerify: true, VerifyConnection: func(state tls.ConnectionState) error {
		if len(state.PeerCertificates) == 0 {
			return targetError{errors.New("tls: failed to verify certificate: none")}
		}
		intermediates := x509.NewCertPool()
		for _, certificate := range state.PeerCertificates[1:] {
			intermediates.AddCert(certificate)
		}
		_, err := state.PeerCertificates[0].Verify(x509.VerifyOptions{Roots: roots, DNSName: host, Intermediates: intermediates})
		if err != nil {
			return targetError{fmt.Errorf("tls: failed to verify certificate: %w", err)}
		}
		return nil
	}}
}

func dns(parent context.Context, proxy C.Proxy, target netip.AddrPort, timeout time.Duration) error {
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	metadata := &C.Metadata{DstIP: target.Addr(), DstPort: target.Port(), NetWork: C.UDP}
	var connection net.PacketConn
	if proxy == nil {
		var err error
		connection, err = dialer.ListenPacket(ctx, "udp", ":0", target)
		if err != nil {
			return err
		}
	} else {
		pc, err := proxy.ListenPacketContext(ctx, metadata)
		if err != nil {
			return err
		}
		connection = pc
	}
	defer connection.Close()
	// A read ignores the context: a target that lost the race is closed at once.
	defer context.AfterFunc(ctx, func() { connection.Close() })()
	deadline, _ := ctx.Deadline()
	if err := connection.SetDeadline(deadline); err != nil {
		return err
	}
	// An unpredictable DNS transaction ID and fixed question validate a UDP reply.
	query := []byte{0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 3, 'c', 'o', 'm', 0, 0, 1, 0, 1}
	if _, err := rand.Read(query[:2]); err != nil {
		return err
	}
	if _, err := connection.WriteTo(query, net.UDPAddrFromAddrPort(target)); err != nil {
		return err
	}
	response := make([]byte, 4096)
	n, source, err := connection.ReadFrom(response)
	if err != nil {
		return err
	}
	var answer dnsmessage.Message
	if answer.Unpack(response[:n]) != nil || answer.ID != uint16(query[0])<<8|uint16(query[1]) || !answer.Response || answer.RCode != dnsmessage.RCodeSuccess || len(answer.Questions) != 1 || len(answer.Answers) == 0 || source.String() != target.String() {
		return targetError{errors.New("udp_response")}
	}
	question := answer.Questions[0]
	if question.Name.String() != "example.com." || question.Type != dnsmessage.TypeA || question.Class != dnsmessage.ClassINET {
		return targetError{errors.New("udp_question")}
	}
	return nil
}

// endpoint dials the server address itself (TCP port of the proxy; 443 for
// UDP-only WireGuard, an IP-level hint) through the same interface and DNS.
func endpoint(parent context.Context, fields map[string]any, timeout time.Duration) string {
	host, _ := fields["server"].(string)
	port := 443
	if fields["type"] != "wireguard" {
		switch value := fields["port"].(type) {
		case int64:
			port = int(value)
		case float64:
			port = int(value)
		default:
			return ""
		}
	}
	if host == "" || port < 1 || port > 65535 {
		return ""
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	ips, err := resolver.LookupIPv4WithResolver(ctx, host, resolver.ProxyServerHostResolver)
	if err != nil || len(ips) == 0 {
		return "unresolved"
	}
	connection, err := dialer.DialContext(ctx, "tcp4", net.JoinHostPort(ips[0].String(), strconv.Itoa(port)))
	if err == nil {
		connection.Close()
		return "reachable"
	}
	text := strings.ToLower(err.Error())
	switch {
	case strings.Contains(text, "refused"):
		return "refused"
	case ctx.Err() != nil || strings.Contains(text, "timeout") || strings.Contains(text, "deadline"):
		return "timeout"
	default:
		return "unreachable"
	}
}
