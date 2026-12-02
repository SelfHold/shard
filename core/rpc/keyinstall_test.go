package rpc

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/SelfHold/shard/core/keyinstall"
	"github.com/SelfHold/shard/core/rpc/pb"
)

func TestInstallKey(t *testing.T) {
	ctx := context.Background()
	s := readyService(t)
	s.KeyTarget = keyinstall.Target{SSHDir: filepath.Join(t.TempDir(), "ssh"), GPGHome: t.TempDir()}
	priv, pub := newSSHKey(t)
	k, err := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_SSH, Title: "k", PrivateKey: priv})
	if err != nil {
		t.Fatal(err)
	}
	put := func(id, name string) (*pb.InstallKeyReply, error) {
		return s.InstallKey(ctx, &pb.InstallKeyRequest{Id: id, FileName: name})
	}
	r, err := put(k.Id, "id_k")
	if err != nil || r.Already {
		t.Fatalf("%v %v", r, err)
	}
	if b, _ := os.ReadFile(r.Where + ".pub"); string(b) != pub+"\n" {
		t.Fatalf("pub %q", b)
	}
	if r, err = put(k.Id, "id_k"); err != nil || !r.Already {
		t.Fatalf("again: %v %v", r, err)
	}
	priv2, _ := newSSHKey(t)
	k2, _ := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_SSH, Title: "k2", PrivateKey: priv2})
	pw, _ := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_PASSWORD, Title: "p", Password: "x"})
	for _, c := range []struct {
		id, name string
		want     codes.Code
	}{
		{k2.Id, "id_k", codes.AlreadyExists},
		{k2.Id, "../x", codes.InvalidArgument},
		{pw.Id, "p", codes.InvalidArgument},
		{"nope", "p", codes.NotFound},
	} {
		if _, err := put(c.id, c.name); status.Code(err) != c.want {
			t.Errorf("%s %s: %v, want %v", c.id, c.name, err, c.want)
		}
	}
	vpn, err := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_VPN, Title: "v", Config: "remote h 5\n<key>\nK\n</key>"})
	if err != nil || vpn.Config != "" || vpn.Url != "h:5" || vpn.KeyType != "openvpn" {
		t.Fatalf("vpn: %v %v", vpn, err)
	}
	if o, err := s.GetSecret(ctx, &pb.IdRequest{Id: vpn.Id}); err != nil || o.Config == "" {
		t.Fatalf("open: %v", err)
	}
	list, _ := s.ListSecrets(ctx, &pb.Empty{})
	for _, en := range list.Entries {
		if en.Config != "" {
			t.Fatal("the list holds a configuration")
		}
	}
	s.KeyTarget.NMCLI = filepath.Join(t.TempDir(), "none")
	if _, err := put(vpn.Id, "v"); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("no nmcli: %v", err)
	}
	if _, err := s.DeriveKey(ctx, &pb.DeriveKeyRequest{Kind: pb.SecretKind_SECRET_VPN, Config: "ca x"}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("derive: %v", err)
	}
	s.Platform = "android"
	if _, err := put(k.Id, "id_k"); status.Code(err) != codes.Unimplemented {
		t.Fatalf("android: %v", err)
	}
}
