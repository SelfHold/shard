package keyinstall

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/SelfHold/shard/core/secrets"
)

const fakeUUID = "11111111-2222-3333-4444-555555555555"

// fakeNM is an nmcli that logs its calls and the imported file.
func fakeNM(t *testing.T, modify string) (Target, string) {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("XDG_RUNTIME_DIR", t.TempDir())
	t.Setenv("XDG_DATA_HOME", filepath.Join(dir, "data"))
	certs := filepath.Join(dir, "data/networkmanagement/certificates/nm-openvpn")
	script := `#!/bin/sh
echo "$*" >> "` + dir + `/log"
case "$*" in
*" show") printf 'Home\nTaken: one\n' ;;
*import*) for f; do :; done
  cp "$f" "` + dir + `/imported"; stat -c %a "$f" > "` + dir + `/mode"
  mkdir -p "` + certs + `"; echo k > "` + certs + `/$(basename "$f" .ovpn)-key.pem"
  echo "Connection 'x' (` + fakeUUID + `) successfully added." ;;
*modify*) ` + modify + ` ;;
esac
`
	nm := filepath.Join(dir, "nmcli")
	if err := os.WriteFile(nm, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	return Target{NMCLI: nm}, dir
}

const vpnConf = "client\r\nremote h 1\r\nauth-user-pass\r\n<key>\r\nK\r\n</key>"

func read(p string) string { b, _ := os.ReadFile(p); return string(b) }

func TestOpenVPN(t *testing.T) {
	tg, dir := fakeNM(t, ":")
	ctx := context.Background()
	r, err := tg.OpenVPN(ctx, "Работа 1", vpnConf, "ann")
	if err != nil || !strings.Contains(r.Where, "Работа 1") {
		t.Fatalf("%+v %v", r, err)
	}
	log := read(dir + "/log")
	for _, s := range []string{"modify uuid " + fakeUUID, "connection.id Работа 1", "autoconnect no", "permissions user:", "+vpn.data username=ann"} {
		if !strings.Contains(log, s) {
			t.Errorf("no %q in %s", s, log)
		}
	}
	if read(dir+"/imported") != strings.ReplaceAll(vpnConf, "\r", "")+"\n" || strings.TrimSpace(read(dir+"/mode")) != "600" {
		t.Error("imported file")
	}
	if left, _ := os.ReadDir(os.Getenv("XDG_RUNTIME_DIR")); len(left) != 0 {
		t.Error("the configuration was left behind")
	}
	if _, err := tg.OpenVPN(ctx, "Taken: one", vpnConf, ""); !errors.Is(err, fs.ErrExist) {
		t.Errorf("taken: %v", err)
	}
	for _, n := range []string{"", " a", "-a", "a\nb"} {
		if _, err := tg.OpenVPN(ctx, n, vpnConf, ""); !errors.Is(err, secrets.ErrInvalid) {
			t.Errorf("%q: %v", n, err)
		}
	}
	if _, err := tg.OpenVPN(ctx, "a", "junk", ""); !errors.Is(err, secrets.ErrInvalid) {
		t.Errorf("junk: %v", err)
	}
	if _, err := (Target{NMCLI: dir + "/none"}).OpenVPN(ctx, "a", vpnConf, ""); !errors.Is(err, ErrNoNM) {
		t.Errorf("no nmcli: %v", err)
	}
}

func TestOpenVPNUndo(t *testing.T) {
	tg, dir := fakeNM(t, "echo denied >&2; exit 4")
	if _, err := tg.OpenVPN(context.Background(), "a", vpnConf, "x,y"); err == nil || !strings.Contains(err.Error(), "denied") {
		t.Fatal(err)
	}
	log := read(dir + "/log")
	if !strings.Contains(log, "delete uuid "+fakeUUID) || strings.Contains(log, "username=") {
		t.Fatal(log)
	}
	if left, _ := filepath.Glob(dir + "/data/networkmanagement/certificates/nm-openvpn/*"); len(left) != 0 {
		t.Fatal("certificates left", left)
	}
}
