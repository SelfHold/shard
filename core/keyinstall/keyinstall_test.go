package keyinstall

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/SelfHold/shard/core/secrets"
)

func TestSSH(t *testing.T) {
	dir := filepath.Join(t.TempDir(), ".ssh")
	tg := Target{SSHDir: dir}
	r, err := tg.SSH("id_work", "PRIVATE\r\nKEY", "ssh-ed25519 AAAA me")
	if err != nil || r.Already || r.Where != filepath.Join(dir, "id_work") {
		t.Fatalf("%+v %v", r, err)
	}
	if b, _ := os.ReadFile(r.Where); string(b) != "PRIVATE\nKEY\n" {
		t.Fatalf("content %q", b)
	}
	if runtime.GOOS != "windows" {
		for p, want := range map[string]fs.FileMode{dir: 0o700, r.Where: 0o600, r.Where + ".pub": 0o644} {
			if st, err := os.Stat(p); err != nil || st.Mode().Perm() != want {
				t.Fatalf("%s: %v %v", p, st.Mode(), err)
			}
		}
	}
	// Again: nothing to do, and loose permissions are repaired.
	os.Chmod(r.Where, 0o644)
	if r, err = tg.SSH("id_work", "PRIVATE\nKEY\n", "ssh-ed25519 AAAA me"); err != nil || !r.Already {
		t.Fatalf("again: %+v %v", r, err)
	}
	if st, _ := os.Stat(r.Where); runtime.GOOS != "windows" && st.Mode().Perm() != 0o600 {
		t.Fatalf("mode %v", st.Mode())
	}
	// Another key under the same name is kept.
	if _, err := tg.SSH("id_work", "OTHER", "ssh-ed25519 BBBB"); !errors.Is(err, fs.ErrExist) {
		t.Fatalf("overwrite: %v", err)
	}
	if b, _ := os.ReadFile(r.Where); string(b) != "PRIVATE\nKEY\n" {
		t.Fatalf("replaced: %q", b)
	}
	// Only the .pub is in the way: the private key is not written either.
	os.WriteFile(filepath.Join(dir, "id_b.pub"), []byte("x"), 0o644)
	if _, err := tg.SSH("id_b", "B", "pub"); !errors.Is(err, fs.ErrExist) {
		t.Fatalf("pub: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dir, "id_b")); err == nil {
		t.Fatal("half installed")
	}
	// A link is never followed.
	if os.Symlink(filepath.Join(dir, "target"), filepath.Join(dir, "id_c")) == nil {
		if _, err := tg.SSH("id_c", "C", "pub"); !errors.Is(err, fs.ErrExist) {
			t.Fatalf("link: %v", err)
		}
	}
	for _, n := range []string{"", "..", ".x", "-i", "a/b", `a\b`, "config", "Known_Hosts", "authorized_keys", "k.pub", "a b", "ключ", "c:x"} {
		if _, err := tg.SSH(n, "K", "p"); !errors.Is(err, secrets.ErrInvalid) {
			t.Errorf("name %q: %v", n, err)
		}
	}
}

// gpgHome makes a throwaway gpg home; its path is short (agent socket).
func gpgHome(t *testing.T) string {
	if _, err := exec.LookPath("gpg"); err != nil || runtime.GOOS == "windows" {
		t.Skip("no gpg")
	}
	h, err := os.MkdirTemp("", "sg")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		exec.Command("gpgconf", "--homedir", h, "--kill", "all").Run()
		os.RemoveAll(h)
	})
	return h
}

func gpgRun(t *testing.T, home string, args ...string) string {
	t.Helper()
	out, err := exec.Command("gpg", append([]string{"--homedir", home, "--batch", "--pinentry-mode", "loopback", "--passphrase", "pass"}, args...)...).Output()
	if err != nil {
		t.Fatalf("gpg %v: %v", args, err)
	}
	return string(out)
}

func TestGPG(t *testing.T) {
	src := gpgHome(t)
	for _, algo := range []string{"future-default", "rsa2048"} {
		id := "Ann <" + algo + "@example.com>"
		gpgRun(t, src, "--quick-generate-key", id, algo, "default", "never")
		private := gpgRun(t, src, "--armor", "--export-secret-keys", id)

		k, err := secrets.GPGPublic(private, "")
		if err != nil || k.UserID != id || len(k.Fingerprint) != 40 || !strings.HasPrefix(k.PublicKey, "-----BEGIN PGP PUBLIC") {
			t.Fatalf("%+v %v", k, err)
		}
		if _, err := secrets.GPGPublic(private, "pass"); err != nil {
			t.Fatalf("passphrase: %v", err)
		}
		if _, err := secrets.GPGPublic(private, "wrong"); !errors.Is(err, secrets.ErrInvalid) {
			t.Fatalf("wrong passphrase: %v", err)
		}
		for _, bad := range []string{"", "x", k.PublicKey, private + private} {
			if _, err := secrets.GPGPublic(bad, ""); !errors.Is(err, secrets.ErrInvalid) {
				t.Fatalf("accepted %.30q: %v", bad, err)
			}
		}

		dst := gpgHome(t)
		tg := Target{GPGHome: dst}
		r, err := tg.GPG(context.Background(), private, k.Fingerprint)
		if err != nil || r.Already {
			t.Fatalf("install: %+v %v", r, err)
		}
		// The installed key signs with its own passphrase.
		in := filepath.Join(dst, "in")
		os.WriteFile(in, []byte("hi"), 0o600)
		gpgRun(t, dst, "--trust-model", "always", "-u", k.Fingerprint, "-o", in+".sig", "--detach-sign", in)
		if r, err = tg.GPG(context.Background(), private, k.Fingerprint); err != nil || !r.Already {
			t.Fatalf("again: %+v %v", r, err)
		}
	}
	if _, err := (Target{GPGHome: gpgHome(t)}).GPG(context.Background(), "junk", "00"); err == nil {
		t.Fatal("junk installed")
	}
}

// A key whose primary half is kept offline (only subkeys exported).
func TestGPGSubkeysOnly(t *testing.T) {
	src := gpgHome(t)
	gpgRun(t, src, "--quick-generate-key", "Bob <b@example.com>", "future-default", "default", "never")
	private := gpgRun(t, src, "--armor", "--export-secret-subkeys", "b@example.com")
	k, err := secrets.GPGPublic(private, "pass")
	if err != nil {
		t.Fatal(err)
	}
	if r, err := (Target{GPGHome: gpgHome(t)}).GPG(context.Background(), private, k.Fingerprint); err != nil || r.Already {
		t.Fatalf("%+v %v", r, err)
	}
}
