package engine

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"

	"github.com/SelfHold/shard/core/secrets"
)

func TestMergePasswordAndTOTP(t *testing.T) {
	ctx := context.Background()
	w := newWorld(t)
	a, b := w.device("laptop"), w.device("phone")

	l, err := a.LoginPut(ctx, Login{URL: "https://git.example/login", Username: "octo", Password: "pw",
		Extra: map[string][]byte{"enclave.scheme": []byte("1")}}, "")
	if err != nil {
		t.Fatal(err)
	}
	totp, err := a.PutSecret(ctx, "", "", secrets.Meta{Kind: secrets.KindTOTP},
		secrets.Data{TOTP: &secrets.TOTP{Secret: "otpauth://totp/Git:octo?secret=JBSWY3DPEHPK3PXP"}, RecoveryCodes: []string{"aaaa-1111\nbbbb-2222"}})
	if err != nil {
		t.Fatal(err)
	}
	pw, _ := a.OpenSecret(l.ID)

	// The user kept the password's fields; the 2FA comes from the other entry.
	got, err := a.MergeSecrets(ctx, pw.ID, pw.Version, pw.Meta, secrets.Data{Password: "pw", Notes: "joined"}, totp.ID, totp.Version)
	if err != nil || !got.HasTOTP || got.Kind != secrets.KindPassword || got.RecoveryLeft != 2 {
		t.Fatalf("merge: %+v %v", got, err)
	}
	b.Sync(ctx)
	if _, err := b.OpenSecret(totp.ID); !errors.Is(err, ErrNotFound) {
		t.Fatalf("2FA entry left: %v", err)
	}
	acc, err := b.OpenSecret(pw.ID)
	if err != nil || acc.Data.TOTP == nil || acc.Data.TOTP.Secret != "JBSWY3DPEHPK3PXP" || acc.Data.Notes != "joined" ||
		string(acc.Data.Extra["enclave.scheme"]) != "1" || acc.Login == nil {
		t.Fatalf("account %+v %+v %v", acc.Meta, acc.Data, err)
	}
	if c := b.TOTPCodes(time.Unix(1_800_000_000, 0)); len(c) != 1 || c[0].ID != pw.ID {
		t.Fatalf("codes %+v", c)
	}
	if _, err := b.UseRecoveryCode(ctx, pw.ID, "aaaa1111"); err != nil {
		t.Fatal(err)
	}

	// A browser saving the login keeps the 2FA it does not know about.
	cur := b.LoginGet([]string{pw.ID})[0]
	cur.Password = "pw2"
	if _, err := b.LoginPut(ctx, cur, cur.Revision); err != nil {
		t.Fatal(err)
	}
	if acc, _ = b.OpenSecret(pw.ID); acc.Data.TOTP == nil || acc.Data.Password != "pw2" || acc.RecoveryLeft != 1 {
		t.Fatalf("after browser save %+v %+v", acc.Meta, acc.Data)
	}

	// An empty secret removes the 2FA from the account.
	if got, err := b.PutSecret(ctx, pw.ID, "", acc.Meta, secrets.Data{Password: "pw2", TOTP: &secrets.TOTP{}}); err != nil || got.HasTOTP {
		t.Fatalf("remove 2FA: %+v %v", got, err)
	}
	if c := b.TOTPCodes(time.Now()); len(c) != 0 {
		t.Fatalf("codes after removal %+v", c)
	}
}

func TestMergeTwoPasswords(t *testing.T) {
	ctx := context.Background()
	a := newWorld(t).device("laptop")

	old, _ := a.PutSecret(ctx, "", "", secrets.Meta{Kind: secrets.KindPassword, Title: "Mail", Username: "me",
		Labels: map[string]string{"enclave.profile": "work"}}, secrets.Data{Password: "one"})
	time.Sleep(10 * time.Millisecond)
	dup, _ := a.PutSecret(ctx, "", "", secrets.Meta{Kind: secrets.KindPassword, Title: "Mail (copy)", Username: "me",
		Labels: map[string]string{"enclave.profile": "home", "parley.box": "1"}}, secrets.Data{Password: "two", Notes: "n"})

	// The answers: the copy's password, the old title. into = dup.
	m := dup.Meta
	m.Title, m.Labels = "Mail", nil
	got, err := a.MergeSecrets(ctx, dup.ID, dup.Version, m, secrets.Data{Password: "two", Notes: "n"}, old.ID, old.Version)
	if err != nil {
		t.Fatal(err)
	}
	if got.Title != "Mail" || !got.Created.Equal(old.Created) ||
		!reflect.DeepEqual(got.Labels, map[string]string{"enclave.profile": "home", "parley.box": "1"}) {
		t.Fatalf("merged %+v", got.Meta)
	}
	if l := a.Safe(); len(l.Entries) != 1 || l.Entries[0].ID != dup.ID {
		t.Fatalf("list %+v", l.Entries)
	}

	// A stale version writes nothing.
	other, _ := a.PutSecret(ctx, "", "", secrets.Meta{Kind: secrets.KindPassword, Title: "x"}, secrets.Data{Password: "x"})
	if _, err := a.MergeSecrets(ctx, other.ID, other.Version, other.Meta, secrets.Data{}, dup.ID, dup.Version); !errors.Is(err, ErrSecretChanged) {
		t.Fatalf("stale: %v", err)
	}
	if _, err := a.MergeSecrets(ctx, other.ID, other.Version, other.Meta, secrets.Data{}, other.ID, other.Version); !errors.Is(err, secrets.ErrInvalid) {
		t.Fatalf("with itself: %v", err)
	}
	if len(a.Safe().Entries) != 2 {
		t.Fatal("a failed merge changed the safe")
	}
}

func TestMergePasswordAndServer(t *testing.T) {
	ctx := context.Background()
	a := newWorld(t).device("laptop")

	sv, err := a.ServerPut(ctx, Server{Name: "box", Host: "10.0.0.1", User: "root", Password: "ssh"}, "")
	if err != nil {
		t.Fatal(err)
	}
	svEntry, _ := a.OpenSecret(sv.ID)
	pw, _ := a.PutSecret(ctx, "", "", secrets.Meta{Kind: secrets.KindPassword, Title: "Grafana"}, secrets.Data{Password: "g"})
	got, err := a.MergeSecrets(ctx, pw.ID, pw.Version, pw.Meta, secrets.Data{Password: "g"}, sv.ID, svEntry.Version)
	if err != nil || got.ServerID != sv.ID {
		t.Fatalf("link: %+v %v", got, err)
	}
	if s, err := a.OpenSecret(sv.ID); err != nil || s.Data.Password != "ssh" {
		t.Fatalf("server after link: %+v %v", s, err)
	}

	// A 2FA entry or a key cannot be the target of a link.
	key, _ := a.PutSecret(ctx, "", "", secrets.Meta{Kind: secrets.KindTOTP, Title: "t"}, secrets.Data{TOTP: &secrets.TOTP{Secret: "JBSWY3DPEHPK3PXP"}})
	m := got.Meta
	m.ServerID = key.ID
	if saved, err := a.PutSecret(ctx, pw.ID, "", m, secrets.Data{Password: "g"}); err != nil || saved.ServerID != "" {
		t.Fatalf("link to a non-server: %+v %v", saved, err)
	}
	if _, err := a.MergeSecrets(ctx, key.ID, key.Version, key.Meta, secrets.Data{}, pw.ID, ""); !errors.Is(err, secrets.ErrInvalid) {
		t.Fatalf("into a 2FA entry: %v", err)
	}
}
