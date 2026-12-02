package secrets

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestGenerate(t *testing.T) {
	cases := []struct {
		name, keyType string
		meta          Meta
		spec          KeySpec
	}{
		{"ssh ed25519", "ssh-ed25519", Meta{Kind: KindSSH, Comment: "me@laptop"}, KeySpec{Algorithm: AlgEd25519}},
		{"ssh rsa", "ssh-rsa", Meta{Kind: KindSSH}, KeySpec{Algorithm: AlgRSA4096}},
		{"gpg ed25519", "ed25519", Meta{Kind: KindGPG}, KeySpec{Algorithm: AlgEd25519, Name: "Ann", Email: "ann@example.com"}},
		{"gpg rsa", "rsa4096", Meta{Kind: KindGPG}, KeySpec{Algorithm: AlgRSA4096, Name: "Ann"}},
		{"evm", "secp256k1", Meta{Kind: KindWeb3, Network: NetworkEVM}, KeySpec{}},
		{"solana", "ed25519", Meta{Kind: KindWeb3, Network: NetworkSolana}, KeySpec{}},
	}
	for _, c := range cases {
		for _, pass := range []string{"", "correct horse"} {
			if c.meta.Kind == KindWeb3 && pass != "" {
				continue
			}
			t.Run(c.name+" "+pass, func(t *testing.T) {
				m, d := c.meta, Data{Passphrase: pass}
				m.Title = "k"
				if err := Generate(m, &d, c.spec); err != nil {
					t.Fatal(err)
				}
				if err := Prepare(&m, &d); err != nil {
					t.Fatal(err)
				}
				if m.KeyType != c.keyType || m.PublicKey == "" {
					t.Fatalf("type %q, public %q", m.KeyType, m.PublicKey)
				}
				if m.Kind == KindSSH && SSHKeyEncrypted(d.PrivateKey) != (pass != "") {
					t.Fatal("encryption does not follow the passphrase")
				}
				if m.Kind == KindGPG && !strings.HasPrefix(m.Comment, "Ann") {
					t.Fatalf("user id %q", m.Comment)
				}
				if pass != "" {
					bad := d
					bad.Passphrase = "wrong"
					if err := Prepare(&m, &bad); !errors.Is(err, ErrInvalid) {
						t.Fatalf("wrong passphrase: %v", err)
					}
				}
				again := Data{}
				if c.spec.Algorithm != AlgRSA4096 { // slow
					if err := Generate(m, &again, c.spec); err != nil || again.PrivateKey == d.PrivateKey {
						t.Fatalf("the same key twice, or %v", err)
					}
				}
			})
		}
	}
}

func TestGenerateRefuses(t *testing.T) {
	for name, c := range map[string]struct {
		meta Meta
		data Data
		spec KeySpec
	}{
		"password":      {Meta{Kind: KindPassword}, Data{}, KeySpec{}},
		"key given":     {Meta{Kind: KindSSH}, Data{PrivateKey: "x"}, KeySpec{Algorithm: AlgEd25519}},
		"ssh algorithm": {Meta{Kind: KindSSH}, Data{}, KeySpec{Algorithm: "dsa"}},
		"gpg algorithm": {Meta{Kind: KindGPG}, Data{}, KeySpec{Name: "Ann"}},
		"no user id":    {Meta{Kind: KindGPG}, Data{}, KeySpec{Algorithm: AlgEd25519, Name: " "}},
		"bad name":      {Meta{Kind: KindGPG}, Data{}, KeySpec{Algorithm: AlgEd25519, Name: "Ann <x>"}},
		"line break":    {Meta{Kind: KindGPG}, Data{}, KeySpec{Algorithm: AlgEd25519, Name: "Ann\nBob"}},
		"network":       {Meta{Kind: KindWeb3, Network: "btc"}, Data{}, KeySpec{}},
	} {
		if err := Generate(c.meta, &c.data, c.spec); !errors.Is(err, ErrInvalid) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

// The keys must work in the real tools, not only in our own parser.
func TestGenerateTools(t *testing.T) {
	run := func(stdin, name string, args ...string) string {
		t.Helper()
		cmd := exec.Command(name, args...)
		cmd.Stdin = strings.NewReader(stdin)
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%s: %v\n%s", name, err, out)
		}
		return string(out)
	}
	for _, alg := range []Algorithm{AlgEd25519, AlgRSA4096} {
		t.Run("ssh "+string(alg), func(t *testing.T) {
			if _, err := exec.LookPath("ssh-keygen"); err != nil {
				t.Skip("no ssh-keygen")
			}
			m, d := Meta{Kind: KindSSH, Title: "k"}, Data{Passphrase: "pw"}
			if err := Generate(m, &d, KeySpec{Algorithm: alg}); err != nil {
				t.Fatal(err)
			}
			if err := Prepare(&m, &d); err != nil {
				t.Fatal(err)
			}
			f := filepath.Join(t.TempDir(), "id")
			if err := os.WriteFile(f, []byte(d.PrivateKey), 0o600); err != nil {
				t.Fatal(err)
			}
			if got := strings.TrimSpace(run("", "ssh-keygen", "-y", "-P", "pw", "-f", f)); got != m.PublicKey {
				t.Fatalf("%q, want %q", got, m.PublicKey)
			}
		})
		t.Run("gpg "+string(alg), func(t *testing.T) {
			if _, err := exec.LookPath("gpg"); err != nil {
				t.Skip("no gpg")
			}
			// A short path: the agent's socket lives in the home.
			home, err := os.MkdirTemp("/tmp", "shgpg")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() {
				_ = exec.Command("gpgconf", "--homedir", home, "--kill", "all").Run()
				_ = os.RemoveAll(home)
			})
			m, d := Meta{Kind: KindGPG, Title: "k"}, Data{Passphrase: "pw"}
			if err := Generate(m, &d, KeySpec{Algorithm: alg, Name: "Ann", Email: "ann@example.com"}); err != nil {
				t.Fatal(err)
			}
			if err := Prepare(&m, &d); err != nil {
				t.Fatal(err)
			}
			base := []string{"--homedir", home, "--batch", "--pinentry-mode", "loopback", "--passphrase", "pw", "--trust-model", "always", "--quiet"}
			gpg := func(stdin string, args ...string) string {
				t.Helper()
				return run(stdin, "gpg", append(append([]string{}, base...), args...)...)
			}
			gpg(d.PrivateKey, "--import")
			if out := gpg("", "--with-colons", "--list-secret-keys"); !strings.Contains(out, m.Fingerprint) {
				t.Fatalf("not imported:\n%s", out)
			}
			gpg(gpg("signed", "--armor", "--sign"), "--verify")
			enc := gpg("hello", "--armor", "--encrypt", "-r", m.Fingerprint)
			if out := gpg(enc, "--decrypt"); !strings.Contains(out, "hello") {
				t.Fatalf("decrypted %q", out)
			}
		})
	}
}
