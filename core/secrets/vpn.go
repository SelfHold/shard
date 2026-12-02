package secrets

import (
	"net"
	"strconv"
	"strings"
)

// VPNOpenVPN is Meta.KeyType of an OpenVPN configuration.
const VPNOpenVPN = "openvpn"

// VPNInfo is what a VPN configuration tells about itself.
type VPNInfo struct {
	Type       string // VPNOpenVPN
	Remote     string // host:port of the first server
	NeedsLogin bool   // auth-user-pass
}

// Directives whose argument names a file on the computer the
// configuration came from; the safe holds only the text.
var ovpnFiles = map[string]bool{
	"ca": true, "cert": true, "key": true, "pkcs12": true, "extra-certs": true, "secret": true,
	"tls-auth": true, "tls-crypt": true, "tls-crypt-v2": true, "crl-verify": true,
	"auth-user-pass": true, "askpass": true, "http-proxy-user-pass": true, "config": true,
}

// ParseOpenVPN checks an .ovpn client configuration. It must be complete:
// certificates and keys inline (<ca>…</ca>), no references to files.
// Errors name directives and never quote inline blocks.
func ParseOpenVPN(text string) (VPNInfo, error) {
	info := VPNInfo{Type: VPNOpenVPN}
	if strings.TrimSpace(text) == "" {
		return info, invalid("the configuration is empty")
	}
	if strings.ContainsRune(text, 0) {
		return info, invalid("not an OpenVPN configuration")
	}
	port, block := "1194", ""
	remotePort := ""
	for i, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(strings.TrimPrefix(line, "\ufeff"))
		if block != "" {
			if line == "</"+block+">" {
				block = ""
			}
			continue
		}
		if line == "" || line[0] == '#' || line[0] == ';' {
			continue
		}
		if line[0] == '<' && strings.HasSuffix(line, ">") {
			// A <connection> block holds directives, the others data.
			if name := line[1 : len(line)-1]; name != "connection" && name != "/connection" {
				if name == "" || name[0] == '/' {
					return info, invalidf("line %d: a block ends that was not opened", i+1)
				}
				block = name
				if name == "auth-user-pass" {
					info.NeedsLogin = true
				}
			}
			continue
		}
		f := strings.Fields(line)
		name := strings.TrimPrefix(f[0], "--")
		args := f[1:]
		for j, a := range args {
			if a[0] == '#' || a[0] == ';' {
				args = args[:j]
				break
			}
		}
		if ovpnFiles[name] && len(args) > 0 && args[0] != "[inline]" {
			return info, invalidf("line %d: %q refers to a separate file; put its content into the configuration (<%s>…</%s>)", i+1, name, name, name)
		}
		switch {
		case name == "auth-user-pass":
			info.NeedsLogin = true
		case (name == "port" || name == "rport") && len(args) > 0:
			port = args[0]
		case name == "remote" && len(args) > 0 && info.Remote == "":
			info.Remote = args[0]
			if len(args) > 1 {
				remotePort = args[1]
			}
		}
	}
	if block != "" {
		return info, invalidf("the block <%s> is not closed", short(block))
	}
	if info.Remote == "" {
		return info, invalid(`not an OpenVPN client configuration: no "remote" line`)
	}
	if remotePort != "" {
		port = remotePort
	}
	if n, err := strconv.Atoi(port); err != nil || n < 1 || n > 65535 {
		return info, invalidf("bad port %q", short(port))
	}
	info.Remote = net.JoinHostPort(strings.Trim(info.Remote, "[]"), port)
	return info, nil
}
