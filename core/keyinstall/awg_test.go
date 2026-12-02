package keyinstall

import (
	"context"
	"encoding/base64"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/SelfHold/shard/core/secrets"
)

func TestAmneziaWG(t *testing.T) {
	dir := t.TempDir()
	tool := func(name, script string) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte("#!/bin/sh\n"+script+"\n"), 0o700); err != nil {
			t.Fatal(err)
		}
		return p
	}
	tg := Target{AWGDir: filepath.Join(dir, "etc/awg"), AWGQuick: tool("awg-quick", ":"),
		Pkexec: tool("pkexec", `echo "$*" >> "`+dir+`/args"; exec "$@"`)}
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	conf := "[Interface]\r\nPrivateKey = " + key + "\r\nJc = 4\r\n[Peer]\r\nPublicKey = " + key + "\r\nEndpoint = h:1\r\n"
	ctx := context.Background()
	r, err := tg.VPN(ctx, "home", conf, "")
	if err != nil || !strings.Contains(r.Where, "awg-quick up home") {
		t.Fatalf("%+v %v", r, err)
	}
	f := filepath.Join(tg.AWGDir, "home.conf")
	if read(f) != strings.ReplaceAll(conf, "\r", "") {
		t.Fatalf("content %q", read(f))
	}
	if st, _ := os.Stat(f); st.Mode().Perm() != 0o600 {
		t.Fatal(st.Mode())
	}
	if strings.Contains(read(dir+"/args"), key) {
		t.Fatal("the key is on the command line")
	}
	if _, err := tg.VPN(ctx, "home", conf, ""); !errors.Is(err, fs.ErrExist) {
		t.Fatalf("overwrite: %v", err)
	}
	os.Symlink(filepath.Join(dir, "elsewhere"), filepath.Join(tg.AWGDir, "link.conf"))
	if _, err := tg.VPN(ctx, "link", conf, ""); !errors.Is(err, fs.ErrExist) {
		t.Fatalf("link: %v", err)
	}
	for _, n := range []string{"", "-a", "..", "a/b", "a b", "$(x)", "sixteen-letters1", "a\n"} {
		if _, err := tg.VPN(ctx, n, conf, ""); !errors.Is(err, secrets.ErrInvalid) {
			t.Errorf("name %q: %v", n, err)
		}
	}
	for name, c := range map[string]string{
		"hook":         strings.Replace(conf, "Jc", "PostUp = touch /x\r\nJc", 1),
		"plain wg":     strings.Replace(conf, "Jc = 4\r\n", "", 1),
		"subscription": `{"auth_data":{"api_key":"TOPSECRET"}}`,
	} {
		if _, err := tg.VPN(ctx, "new", c, ""); !errors.Is(err, secrets.ErrInvalid) || strings.Contains(err.Error(), "TOPSECRET") {
			t.Errorf("%s: %v", name, err)
		}
	}
	denied := tg
	denied.Pkexec = tool("denied", "exit 126")
	if _, err := denied.VPN(ctx, "new", conf, ""); !errors.Is(err, ErrNotHere) {
		t.Errorf("denied: %v", err)
	}
	none := tg
	none.AWGQuick = filepath.Join(dir, "none")
	if _, err := none.VPN(ctx, "new", conf, ""); !errors.Is(err, ErrNotHere) {
		t.Errorf("no awg-quick: %v", err)
	}
	if _, err := os.Stat(filepath.Join(tg.AWGDir, "new.conf")); err == nil {
		t.Error("written")
	}
}
