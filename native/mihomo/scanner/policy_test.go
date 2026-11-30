package scanner

import (
	"encoding/json"
	"net/netip"
	"os"
	"testing"
)

// The corpus is shared with the Dart TlsScanTarget test.
func TestPublicMatchesSharedCorpus(t *testing.T) {
	raw, err := os.ReadFile("../../../schemas/fixtures/tls-scan-targets.json")
	if err != nil {
		t.Fatal(err)
	}
	var corpus struct {
		Accept []string `json:"accept"`
		Reject []string `json:"reject"`
	}
	if err := json.Unmarshal(raw, &corpus); err != nil {
		t.Fatal(err)
	}
	if len(corpus.Accept) == 0 || len(corpus.Reject) == 0 {
		t.Fatal("empty corpus")
	}
	for want, list := range map[bool][]string{true: corpus.Accept, false: corpus.Reject} {
		for _, s := range list {
			ip, err := netip.ParseAddr(s)
			if err != nil {
				t.Fatalf("%s: %v", s, err)
			}
			if got := public(ip); got != want {
				t.Errorf("public(%s) = %v, want %v", s, got, want)
			}
		}
	}
}
