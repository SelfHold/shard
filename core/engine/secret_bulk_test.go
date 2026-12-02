package engine

import (
	"context"
	"errors"
	"reflect"
	"testing"

	"github.com/SelfHold/shard/core/secrets"
)

func TestBulkSecrets(t *testing.T) {
	ctx := context.Background()
	w := newWorld(t)
	a, b := w.device("laptop"), w.device("phone")
	put := func(title, group string) secrets.Entry {
		t.Helper()
		en, err := a.PutSecret(ctx, "", "", secrets.Meta{Kind: secrets.KindPassword, Title: title, Group: group, URL: "https://x.example/",
			Labels: map[string]string{"enclave.profile": "p1"}},
			secrets.Data{Password: "pw-" + title, Notes: "n", Extra: map[string][]byte{"enclave.x": []byte("y")}})
		if err != nil {
			t.Fatal(err)
		}
		return en
	}
	work, err := a.PutSecretGroup(ctx, "", secrets.GroupMeta{Name: "Work"})
	if err != nil {
		t.Fatal(err)
	}
	one, two, three := put("one", ""), put("two", ""), put("three", work.ID)
	before, err := a.OpenSecret(one.ID)
	if err != nil {
		t.Fatal(err)
	}

	// Twice the same id, an unknown one, a group, one already there.
	n, err := a.MoveSecrets(ctx, []string{one.ID, one.ID, two.ID, three.ID, "gone", work.ID}, work.ID)
	if err != nil || n != 2 {
		t.Fatalf("moved %d %v", n, err)
	}
	if err := b.Sync(ctx); err != nil {
		t.Fatal(err)
	}
	got, err := b.OpenSecret(one.ID)
	if err != nil || got.Group != work.ID {
		t.Fatalf("moved entry: %+v %v", got, err)
	}
	// Nothing but the group (and the change time) differs.
	got.Group, got.Updated = before.Group, before.Updated
	if !reflect.DeepEqual(got.Meta, before.Meta) || !reflect.DeepEqual(got.Data, before.Data) {
		t.Fatalf("moving changed the entry: %+v, was %+v", got, before)
	}
	if same, err := b.OpenSecret(three.ID); err != nil || same.Version != three.Version {
		t.Fatalf("an entry already in the group was rewritten: %v", err)
	}
	if _, err := a.MoveSecrets(ctx, []string{one.ID}, "gone"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("unknown group: %v", err)
	}
	if _, err := a.MoveSecrets(ctx, []string{three.ID}, one.ID); !errors.Is(err, ErrNotFound) {
		t.Fatalf("an entry as the group: %v", err)
	}
	if n, err := a.MoveSecrets(ctx, []string{three.ID}, ""); err != nil || n != 1 {
		t.Fatalf("out of the group: %d %v", n, err)
	}

	// A conflict copy is moved and deleted under its own id.
	if err := b.Sync(ctx); err != nil {
		t.Fatal(err)
	}
	cur, _ := a.OpenSecret(two.ID)
	for _, d := range []*Engine{a, b} {
		if _, err := d.PutSecret(ctx, two.ID, cur.Version, cur.Meta, *cur.Data); err != nil {
			t.Fatal(err)
		}
	}
	for _, d := range []*Engine{a, b, a} {
		if err := d.Sync(ctx); err != nil {
			t.Fatal(err)
		}
	}
	copyID := ""
	for _, en := range a.Safe().Entries {
		if en.ConflictOf != "" {
			copyID = en.ID
		}
	}
	if n, err := a.MoveSecrets(ctx, []string{copyID}, ""); err != nil || n != 1 {
		t.Fatalf("move the copy: %d %v", n, err)
	}
	if en, err := a.OpenSecret(copyID); err != nil || en.Group != "" || en.Data.Password != "pw-two" {
		t.Fatalf("moved copy: %+v %v", en, err)
	}

	// Groups and unknown ids are left alone.
	if n, err := a.DeleteSecrets(ctx, []string{one.ID, copyID, copyID, "gone", work.ID}); err != nil || n != 2 {
		t.Fatalf("deleted %d %v", n, err)
	}
	if err := b.Sync(ctx); err != nil {
		t.Fatal(err)
	}
	if l := b.Safe(); len(l.Groups) != 1 || len(l.Entries) != 2 || l.Broken != 0 {
		t.Fatalf("other device sees %+v", l)
	}
}

// A site the browser must not save is no entry of the list: bulk changes
// never touch it.
func TestBulkSkipsNeverSave(t *testing.T) {
	ctx := context.Background()
	a := newWorld(t).device("laptop")
	l, err := a.LoginPut(ctx, Login{SignonRealm: "https://x.example/", URL: "https://x.example/", Blocked: true}, "")
	if err != nil {
		t.Fatal(err)
	}
	if n, err := a.MoveSecrets(ctx, []string{l.ID}, ""); n != 0 || err != nil {
		t.Fatalf("moved %d %v", n, err)
	}
	if n, err := a.DeleteSecrets(ctx, []string{l.ID}); n != 0 || err != nil || len(a.LoginRevisions()) != 1 {
		t.Fatalf("deleted %d %v", n, err)
	}
}
