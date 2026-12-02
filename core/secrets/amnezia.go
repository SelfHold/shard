package secrets

import (
	"bytes"
	"compress/zlib"
	"encoding/base64"
	"encoding/json"
	"io"
	"net"
	"strconv"
	"strings"
)

// Types of VPN configurations besides VPNOpenVPN (Meta.KeyType).
const (
	VPNWireGuard = "wireguard" // a .conf file
	VPNAmneziaWG = "amneziawg" // a .conf file with AmneziaWG parameters
	// AmneziaVPN keys (vpn://…), by what is in them.
	VPNKeyOpenVPN = "amnezia-openvpn" // a whole OpenVPN configuration
	VPNKeyAWG     = "amnezia-awg"     // a whole AmneziaWG configuration
	VPNKeyOther   = "amnezia"         // a protocol only AmneziaVPN runs
	VPNKeyAPI     = "amnezia-api"     // a subscription (Premium, Free): no tunnel in it
)

// VPN is a checked VPN configuration.
type VPN struct {
	Type   string
	Remote string // host:port, or host; "" for a subscription
	Label  string // what a key tells about itself; not secret
	Text   string // the configuration as it is stored
	// What can be installed without AmneziaVPN: the type (VPNOpenVPN or
	// VPNAmneziaWG) and the text; "" = nothing. Secret.
	NativeType, Native string
}

// maxVPNKey limits what a vpn:// key may unpack to.
const maxVPNKey = 1 << 20

// ParseVPN recognizes and checks an OpenVPN, WireGuard or AmneziaWG
// configuration or an AmneziaVPN key (vpn://, its bare base64, or JSON).
// Errors never quote the configuration's secrets.
func ParseVPN(text string) (VPN, error) {
	text = strings.TrimSpace(strings.TrimPrefix(strings.ReplaceAll(text, "\r\n", "\n"), "\ufeff"))
	if len(text) >= 6 && strings.EqualFold(text[:6], "vpn://") {
		return parseKey(text[6:])
	}
	if strings.HasPrefix(text, "{") {
		return parseKeyJSON([]byte(text), text+"\n")
	}
	if isWireGuard(text) {
		return parseWireGuard(text + "\n")
	}
	if len(text) >= 24 && strings.Trim(strings.Join(strings.Fields(text), ""), base64Chars) == "" {
		// Real configurations have dots, colons or brackets.
		return parseKey(text)
	}
	info, err := ParseOpenVPN(text)
	if err != nil {
		return VPN{}, err
	}
	return VPN{Type: VPNOpenVPN, Remote: info.Remote, Text: text + "\n", NativeType: VPNOpenVPN, Native: text + "\n"}, nil
}

const base64Chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/-_="

// parseKey unpacks a key without its vpn://: base64 of JSON, or of 4 bytes
// (Qt's length, which subscriptions fill with a constant) and zlib data.
func parseKey(s string) (VPN, error) {
	s = strings.TrimRight(strings.Join(strings.Fields(s), ""), "=")
	s = strings.NewReplacer("+", "-", "/", "_").Replace(s)
	raw, err := base64.RawURLEncoding.DecodeString(s)
	if err != nil || len(raw) == 0 {
		return VPN{}, invalid("not an AmneziaVPN key: it is damaged or incomplete")
	}
	defer wipe(raw)
	plain := raw
	if raw[0] != '{' {
		if len(raw) < 5 {
			return VPN{}, invalid("not an AmneziaVPN key: it is too short")
		}
		z, err := zlib.NewReader(bytes.NewReader(raw[4:]))
		if err != nil {
			return VPN{}, invalid("not an AmneziaVPN key: it is damaged or of an unknown version")
		}
		if plain, err = io.ReadAll(io.LimitReader(z, maxVPNKey+1)); err != nil {
			return VPN{}, invalid("the AmneziaVPN key is damaged or incomplete")
		}
		defer wipe(plain)
		if len(plain) > maxVPNKey {
			return VPN{}, invalid("the AmneziaVPN key is too large")
		}
	}
	return parseKeyJSON(plain, "vpn://"+s+"\n")
}

type object = map[string]any

func sub(o object, key string) object { v, _ := o[key].(object); return v }

// str reads a string or a number.
func str(o object, key string) string {
	switch v := o[key].(type) {
	case string:
		return strings.TrimSpace(v)
	case json.Number:
		return v.String()
	}
	return ""
}

func parseKeyJSON(plain []byte, text string) (VPN, error) {
	dec := json.NewDecoder(bytes.NewReader(plain))
	dec.UseNumber()
	var o object
	if err := dec.Decode(&o); err != nil {
		// The error would quote the key.
		return VPN{}, invalid("not an AmneziaVPN key: no readable content")
	}
	v := VPN{Type: VPNKeyOther, Text: text}
	name := str(o, "description")
	if name == "" {
		name = str(o, "name")
	}
	api := sub(o, "api_config")
	if str(o, "api_key") != "" || str(sub(o, "auth_data"), "api_key") != "" {
		v.Type = VPNKeyAPI
		service := str(api, "service_type")
		if service == "" {
			service = name
		}
		v.Label = label(service, str(api, "user_country_code"))
		if v.Label == "" {
			v.Label = "Amnezia"
		}
		return v, nil
	}
	v.Remote = str(o, "hostName")
	list, _ := o["containers"].([]any)
	if len(list) == 0 && v.Remote == "" {
		return VPN{}, invalid("not an AmneziaVPN key: neither a server nor a subscription in it")
	}
	if v.Remote != "" && (len(v.Remote) > 255 || strings.ContainsAny(v.Remote, " \t\r\n/@")) {
		return VPN{}, invalid("the AmneziaVPN key has a bad server address")
	}
	var chosen object
	want := str(o, "defaultContainer")
	for i, c := range list {
		if c, ok := c.(object); ok && (i == 0 || str(c, "container") == want) {
			chosen = c
			if str(c, "container") == want {
				break
			}
		}
	}
	container := str(chosen, "container")
	v.Label = label(name, strings.TrimPrefix(container, "amnezia-"))
	proto, kind := "", ""
	switch container {
	case "amnezia-awg", "amnezia-awg2":
		proto, kind = "awg", VPNAmneziaWG
	case "amnezia-wireguard":
		proto = "wireguard"
	case "amnezia-openvpn": // not -cloak: that needs AmneziaVPN
		proto, kind = "openvpn", VPNOpenVPN
	}
	conf := sub(chosen, proto)
	native := nativeConfig(conf, o)
	if native == "" {
		v.Remote = addPort(v.Remote, str(conf, "port"))
		return v, nil
	}
	// A part that cannot be used on its own still is a key for AmneziaVPN.
	switch {
	case proto == "openvpn":
		if info, err := ParseOpenVPN(native); err == nil {
			v.Remote, v.Type, v.NativeType, v.Native = info.Remote, VPNKeyOpenVPN, kind, native
		}
	default:
		if w, err := parseWireGuard(native); err == nil {
			v.Remote = w.Remote
			if w.Type == VPNAmneziaWG && kind == VPNAmneziaWG {
				v.Type, v.NativeType, v.Native = VPNKeyAWG, kind, native
			}
		}
	}
	return v, nil
}

// nativeConfig takes the client's configuration out of a protocol's
// last_config and fills in the DNS servers the key names. "" = none, or
// one with other placeholders, which only AmneziaVPN can fill.
func nativeConfig(proto, key object) string {
	var last object
	if err := json.Unmarshal([]byte(str(proto, "last_config")), &last); err != nil {
		return ""
	}
	text := strings.ReplaceAll(str(last, "config"), "\r\n", "\n")
	if text == "" {
		return ""
	}
	for name, field := range map[string]string{"$PRIMARY_DNS": "dns1", "$SECONDARY_DNS": "dns2"} {
		if !strings.Contains(text, name) {
			continue
		}
		dns := str(key, field)
		if net.ParseIP(dns) == nil {
			return ""
		}
		text = strings.ReplaceAll(text, name, dns)
	}
	if strings.Contains(text, "$") {
		return ""
	}
	return text + "\n"
}

// label joins what is worth showing in a list, on one short line.
func label(parts ...string) string {
	var out []string
	for _, p := range parts {
		if p = strings.Join(strings.Fields(p), " "); p != "" {
			out = append(out, p)
		}
	}
	r := []rune(strings.Join(out, " · "))
	return string(r[:min(len(r), 120)])
}

func addPort(host, port string) string {
	if n, err := strconv.Atoi(port); host == "" || err != nil || n < 1 || n > 65535 {
		return host
	}
	return net.JoinHostPort(strings.Trim(host, "[]"), port)
}

// Keys AmneziaWG adds to [Interface].
var awgKeys = map[string]bool{
	"jc": true, "jmin": true, "jmax": true, "s1": true, "s2": true, "s3": true, "s4": true,
	"h1": true, "h2": true, "h3": true, "h4": true, "i1": true, "i2": true, "i3": true, "i4": true, "i5": true,
	"headerprotectionkey": true, "contentpaddingaddition": true, "rekeyaftertime": true, "rekeytimeout": true,
	"rejectaftertime": true, "keepalivetimeout": true, "maxhandshakeattempts": true, "randomtrailers": true,
	"disablecookies": true,
}

func isWireGuard(text string) bool {
	for _, l := range strings.Split(text, "\n") {
		if strings.EqualFold(strings.TrimSpace(l), "[interface]") {
			return true
		}
	}
	return false
}

// wgLines calls f for every "key = value" line of a WireGuard file, keys
// and sections in lower case. Like wg-quick, # starts a comment.
func wgLines(text string, f func(section, key, value string)) {
	section := ""
	for _, l := range strings.Split(text, "\n") {
		l, _, _ = strings.Cut(l, "#")
		l = strings.TrimSpace(l)
		if strings.HasPrefix(l, "[") {
			section = strings.ToLower(strings.Trim(l, "[]"))
		} else if k, v, ok := strings.Cut(l, "="); ok {
			f(section, strings.ToLower(strings.TrimSpace(k)), strings.TrimSpace(v))
		}
	}
}

func parseWireGuard(text string) (VPN, error) {
	v := VPN{Type: VPNWireGuard, Text: text}
	private, public, endpoint := "", "", ""
	wgLines(text, func(section, key, value string) {
		switch {
		case section == "interface" && key == "privatekey":
			private = value
		case section == "interface" && awgKeys[key]:
			v.Type = VPNAmneziaWG
		case section == "peer" && key == "publickey" && public == "":
			public = value
		case section == "peer" && key == "endpoint" && endpoint == "":
			endpoint = value
		}
	})
	for _, k := range []struct{ name, value string }{{"PrivateKey", private}, {"PublicKey", public}} {
		if b, err := base64.StdEncoding.DecodeString(k.value); err != nil || len(b) != 32 {
			return VPN{}, invalidf("the WireGuard configuration has no valid %s", k.name)
		}
	}
	host, port, err := net.SplitHostPort(endpoint)
	if err != nil || host == "" {
		return VPN{}, invalid("the WireGuard configuration has no Endpoint (host:port)")
	}
	if _, err := parsePort(port); err != nil {
		return VPN{}, err
	}
	v.Remote = net.JoinHostPort(host, port)
	if v.Type == VPNAmneziaWG {
		v.NativeType, v.Native = VPNAmneziaWG, text
	}
	return v, nil
}

// WireGuardHooks names the directives of a WireGuard file that make
// wg-quick run commands as root, or rewrite the file.
func WireGuardHooks(text string) []string {
	var out []string
	wgLines(text, func(_, key, _ string) {
		for _, h := range []string{"PreUp", "PostUp", "PreDown", "PostDown", "SaveConfig"} {
			if strings.EqualFold(key, h) && !containsStr(out, h) {
				out = append(out, h)
			}
		}
	})
	return out
}
