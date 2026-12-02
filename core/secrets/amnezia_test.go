package secrets

import (
	"bytes"
	"compress/zlib"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

var (
	wgKey   = base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{7}, 32))
	wgConf  = "[Interface]\nPrivateKey = " + wgKey + "\nAddress = 10.8.1.2/32\n[Peer]\nPublicKey = " + wgKey + "\nEndpoint = vpn.example.com:51820\n"
	awgConf = strings.Replace(wgConf, "Address", "Jc = 4\nH1 = 5\nDNS = $PRIMARY_DNS, $SECONDARY_DNS\nAddress", 1)
)

// packKey makes a key as AmneziaVPN does; the header is not always the length.
func packKey(t *testing.T, header string, v any) string {
	t.Helper()
	j, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	var b bytes.Buffer
	b.WriteString(header)
	z := zlib.NewWriter(&b)
	z.Write(j)
	z.Close()
	return "vpn://" + base64.RawURLEncoding.EncodeToString(b.Bytes())
}

func hosted(container, proto, conf string) object {
	last, _ := json.Marshal(object{"config": conf, "client_priv_key": wgKey})
	return object{"hostName": "203.0.113.5", "description": "My server", "defaultContainer": container, "dns1": "1.1.1.1", "dns2": "1.0.0.1",
		"containers": []any{object{"container": "amnezia-xray"}, object{"container": container, proto: object{"last_config": string(last), "port": "33"}}}}
}

func TestParseVPN(t *testing.T) {
	premium := object{"name": "Amnezia Premium", "config_version": 2, "auth_data": object{"api_key": "TOPSECRET"},
		"api_config": object{"service_type": "amnezia-premium", "service_protocol": "awg", "user_country_code": "de"}}
	key := packKey(t, "\x00\x00\x00\xff", premium)
	j, _ := json.Marshal(premium)
	bare := strings.TrimPrefix(key, "vpn://")
	for name, c := range map[string]struct{ text, typ, remote, label, native string }{
		"premium":     {key, VPNKeyAPI, "", "amnezia-premium · de", ""},
		"bare base64": {bare, VPNKeyAPI, "", "amnezia-premium · de", ""},
		"wrapped":     {" VPN://" + bare[:20] + "\r\n" + bare[20:] + "==\n", VPNKeyAPI, "", "amnezia-premium · de", ""},
		"std base64":  {strings.NewReplacer("-", "+", "_", "/").Replace(bare), VPNKeyAPI, "", "amnezia-premium · de", ""},
		"plain json":  {"vpn://" + base64.URLEncoding.EncodeToString(j), VPNKeyAPI, "", "amnezia-premium · de", ""},
		"json":        {string(j), VPNKeyAPI, "", "amnezia-premium · de", ""},
		"old api":     {packKey(t, "0000", object{"config_version": 1, "api_endpoint": "https://x", "api_key": "TOPSECRET", "description": "Free"}), VPNKeyAPI, "", "Free", ""},
		"awg":         {packKey(t, "0000", hosted("amnezia-awg", "awg", awgConf)), VPNKeyAWG, "vpn.example.com:51820", "My server · awg", VPNAmneziaWG},
		"openvpn":     {packKey(t, "0000", hosted("amnezia-openvpn", "openvpn", "client\nremote o.example.com 5")), VPNKeyOpenVPN, "o.example.com:5", "My server · openvpn", VPNOpenVPN},
		"cloak":       {packKey(t, "0000", hosted("amnezia-openvpn-cloak", "openvpn", "client\nremote o 5")), VPNKeyOther, "203.0.113.5", "My server · openvpn-cloak", ""},
		"xray":        {packKey(t, "0000", hosted("amnezia-xray", "xray", "{}")), VPNKeyOther, "203.0.113.5", "My server · xray", ""},
		"placeholder": {packKey(t, "0000", hosted("amnezia-awg", "awg", strings.Replace(awgConf, wgKey, "$WIREGUARD_CLIENT_PRIVATE_KEY", 1))), VPNKeyOther, "203.0.113.5:33", "My server · awg", ""},
		"awg file":    {strings.ReplaceAll(awgConf, "\n", "\r\n"), VPNAmneziaWG, "vpn.example.com:51820", "", VPNAmneziaWG},
		"wg file":     {wgConf, VPNWireGuard, "vpn.example.com:51820", "", ""},
		"ovpn":        {"client\nremote h 5", VPNOpenVPN, "h:5", "", VPNOpenVPN},
	} {
		v, err := ParseVPN(c.text)
		if err != nil || v.Type != c.typ || v.Remote != c.remote || v.Label != c.label || v.NativeType != c.native || (v.Native != "") != (c.native != "") {
			t.Errorf("%s: %s %q %q %q %v", name, v.Type, v.Remote, v.Label, v.NativeType, err)
			continue
		}
		again, err := ParseVPN(v.Text)
		if err != nil || again != v {
			t.Errorf("%s: not stable (%v)", name, err)
		}
		if name == "bare base64" && v.Text != key+"\n" {
			t.Errorf("not the vpn:// form")
		}
		if name == "awg" && !strings.Contains(v.Native, "DNS = 1.1.1.1, 1.0.0.1\n") {
			t.Errorf("DNS not filled in")
		}
	}
	bomb := packKey(t, "0000", object{"hostName": strings.Repeat("a", maxVPNKey)})
	for _, bad := range []string{"", "vpn://", "vpn://!!", "vpn://AAAA", key[:len(key)-30], bomb, "{", `{"a":"TOPSECRET"}`, `{"a":TOPSECRET}`,
		packKey(t, "0000", object{"x": "TOPSECRET"}), "QUJDREVGR0hJSktMTU5PUFFSU1RVVldY",
		"[Interface]\nPrivateKey = TOPSECRET\n", strings.Replace(wgConf, ":51820", "", 1), strings.Replace(wgConf, "51820", "0", 1)} {
		if _, err := ParseVPN(bad); !errors.Is(err, ErrInvalid) || strings.Contains(err.Error(), "TOPSECRET") {
			t.Errorf("%.40q: %v", bad, err)
		}
	}
}

func TestPrepareAmneziaKey(t *testing.T) {
	key := packKey(t, "\x00\x00\x00\xff", object{"auth_data": object{"api_key": "TOPSECRET"}, "api_config": object{"service_type": "amnezia-free"}})
	m, d := Meta{Kind: KindVPN, Title: "A", URL: "typed", Comment: "typed"}, Data{Config: key}
	if err := Prepare(&m, &d); err != nil || m.URL != "" || m.Comment != "amnezia-free" || m.KeyType != VPNKeyAPI || d.Config != key+"\n" {
		t.Fatalf("%+v %v", m, err)
	}
	// The listed part must not hold the key.
	if b, _ := json.Marshal(m); strings.Contains(string(b), "TOPSECRET") || strings.Contains(string(b), "vpn://") {
		t.Fatal("secret in the meta")
	}
}

func TestWireGuardHooks(t *testing.T) {
	if h := WireGuardHooks("[Interface]\n postup=x\nPreDown = y\n# PreUp = z\nPOSTUP = w\n"); strings.Join(h, ",") != "PostUp,PreDown" {
		t.Fatal(h)
	}
}
