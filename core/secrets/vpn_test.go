package secrets

import (
	"errors"
	"strings"
	"testing"
)

const testOVPN = "client\r\ndev tun\r\nremote vpn.example.com 443 # main\r\nremote b.example.com\r\nauth-user-pass\r\n" +
	"<ca>\r\nremote not.a.directive\r\n</ca>\r\n<key>\r\nTOPSECRET\r\n</key>\r\n"

func TestParseOpenVPN(t *testing.T) {
	for text, want := range map[string]VPNInfo{
		testOVPN:                                {VPNOpenVPN, "vpn.example.com:443", true},
		"remote h\nport 1200":                   {VPNOpenVPN, "h:1200", false},
		"remote h\n# ca x\nca [inline]":         {VPNOpenVPN, "h:1194", false},
		"remote fd00::1 5":                      {VPNOpenVPN, "[fd00::1]:5", false},
		"<connection>\nremote c\n</connection>": {VPNOpenVPN, "c:1194", false},
	} {
		if got, err := ParseOpenVPN(text); err != nil || got != want {
			t.Errorf("%.30q: %+v %v", text, got, err)
		}
	}
	for _, bad := range []string{"", "hello", "remote", "remote h 0", "remote h x", "remote h\nca ca.crt", "remote h\nauth-user-pass pass.txt",
		"remote h\n<key>\nTOPSECRET", "remote h\n</ca>", "remote h\x00"} {
		if _, err := ParseOpenVPN(bad); !errors.Is(err, ErrInvalid) || strings.Contains(err.Error(), "TOPSECRET") {
			t.Errorf("%q: %v", bad, err)
		}
	}
}

func TestPrepareVPN(t *testing.T) {
	m, d := Meta{Kind: KindVPN, Title: "Work", URL: "typed"}, Data{Config: testOVPN, Password: "p", PrivateKey: "x"}
	if err := Prepare(&m, &d); err != nil {
		t.Fatal(err)
	}
	if m.URL != "vpn.example.com:443" || m.KeyType != VPNOpenVPN || d.PrivateKey != "" || d.Password != "p" || strings.Contains(d.Config, "\r") {
		t.Fatalf("%+v", m)
	}
	// Other kinds keep no configuration.
	m, d = Meta{Kind: KindPassword, Title: "t"}, Data{Config: testOVPN}
	if err := Prepare(&m, &d); err != nil || d.Config != "" {
		t.Fatal(err)
	}
	m, d = Meta{Kind: KindVPN, Title: "big"}, Data{Config: "remote h\n#" + strings.Repeat("x", maxText)}
	if err := Prepare(&m, &d); !errors.Is(err, ErrInvalid) {
		t.Fatal(err)
	}
}
