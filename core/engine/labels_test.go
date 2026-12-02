package engine

import (
	"context"
	"reflect"
	"testing"

	"github.com/SelfHold/shard/core/secrets"
)

func TestLoginLabels(t *testing.T) {
	ctx := context.Background()
	a := newWorld(t).device("laptop")

	l, err := a.LoginPut(ctx, Login{URL: "https://site.example/", Username: "u", Password: "p",
		Labels: map[string]string{"enclave.profile": "slot-a"},
		Extra:  map[string][]byte{"enclave.profile": []byte("slot-a"), "enclave.scheme": []byte("0")}}, "")
	if err != nil {
		t.Fatal(err)
	}
	// Listed without data, unlike extra.
	list, _ := a.LoginList("", "", false)
	if len(list) != 1 || list[0].Labels["enclave.profile"] != "slot-a" || list[0].Extra != nil {
		t.Fatalf("list: %+v", list)
	}
	if got := a.Safe().Entries; len(got) != 1 || got[0].Labels["enclave.profile"] != "slot-a" {
		t.Fatalf("safe: %+v", got)
	}

	// Edited in Shard by an editor that does not touch labels: kept.
	en, err := a.OpenSecret(l.ID)
	if err != nil {
		t.Fatal(err)
	}
	en, err = a.PutSecret(ctx, l.ID, en.Version, secrets.Meta{Kind: secrets.KindPassword, Title: "Site",
		Username: "u", URL: "https://site.example/"}, secrets.Data{Password: "p2"})
	if err != nil {
		t.Fatal(err)
	}
	got := a.LoginGet([]string{l.ID})
	if len(got) != 1 || got[0].Labels["enclave.profile"] != "slot-a" || string(got[0].Extra["enclave.profile"]) != "slot-a" {
		t.Fatalf("kept: %+v", got)
	}

	// Moved to another profile in Shard: the extra field of that name
	// goes, the others stay.
	if _, err := a.PutSecret(ctx, l.ID, en.Version, secrets.Meta{Kind: secrets.KindPassword, Title: "Site",
		Username: "u", URL: "https://site.example/", Labels: map[string]string{"enclave.profile": "slot-b"}},
		secrets.Data{Password: "p2"}); err != nil {
		t.Fatal(err)
	}
	got = a.LoginGet([]string{l.ID})
	if len(got) != 1 || !reflect.DeepEqual(got[0].Labels, map[string]string{"enclave.profile": "slot-b"}) ||
		got[0].Extra["enclave.profile"] != nil || string(got[0].Extra["enclave.scheme"]) != "0" {
		t.Fatalf("moved: %+v", got)
	}

	// Cleared: an empty map (not nil) removes every label.
	en, _ = a.OpenSecret(l.ID)
	if _, err := a.PutSecret(ctx, l.ID, en.Version, secrets.Meta{Kind: secrets.KindPassword, Title: "Site",
		Username: "u", URL: "https://site.example/", Labels: map[string]string{}}, secrets.Data{Password: "p2"}); err != nil {
		t.Fatal(err)
	}
	if got = a.LoginGet([]string{l.ID}); len(got) != 1 || got[0].Labels != nil {
		t.Fatalf("cleared: %+v", got)
	}

	// Bad labels are refused.
	for _, bad := range []map[string]string{{"noapp": "x"}, {".name": "x"}, {"app.": "x"}} {
		if _, err := a.LoginPut(ctx, Login{URL: "https://bad.example/", Password: "p", Labels: bad}, ""); err == nil {
			t.Errorf("label %v accepted", bad)
		}
	}
}

func TestLabelKinds(t *testing.T) {
	ctx := context.Background()
	w := newWorld(t)
	a, b := w.device("laptop"), w.device("phone")

	if got := a.LabelKinds(); len(got) != 0 {
		t.Fatalf("no records: %+v", got)
	}
	v1, err := a.AppPut(ctx, "enclave", LabelsKey, "", []byte(`{"labels": {
		"enclave.profile": {"name": "Enclave profile", "values": {"slot-a": "Work"}},
		"parley.account": {"name": "not its own", "values": {"x": "y"}}}}`))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := a.AppPut(ctx, "parley", LabelsKey, "", []byte(`not json`)); err != nil {
		t.Fatal(err)
	}
	if err := b.Sync(ctx); err != nil {
		t.Fatal(err)
	}
	// Two devices write at once: both versions count.
	if _, err := a.AppPut(ctx, "enclave", LabelsKey, v1.Revision, []byte(`{"labels": {
		"enclave.profile": {"name": "Enclave profile", "values": {"slot-a": "Work"}}}}`)); err != nil {
		t.Fatal(err)
	}
	if _, err := b.AppPut(ctx, "enclave", LabelsKey, v1.Revision, []byte(`{"labels": {
		"enclave.profile": {"values": {"slot-b": "Home", "slot-c": " "}}}}`)); err != nil {
		t.Fatal(err)
	}
	for _, e := range []*Engine{a, b, a} {
		if err := e.Sync(ctx); err != nil {
			t.Fatal(err)
		}
	}
	want := []LabelKind{{Key: "enclave.profile", App: "enclave", Name: "Enclave profile",
		Values: map[string]string{"slot-a": "Work", "slot-b": "Home"}}}
	for _, e := range []*Engine{a, b} {
		if got := e.LabelKinds(); !reflect.DeepEqual(got, want) {
			t.Fatalf("label kinds: %+v", got)
		}
	}
}
