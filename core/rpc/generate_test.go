package rpc

import (
	"context"
	"strings"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/SelfHold/shard/core/rpc/pb"
)

func TestPutSecretGenerates(t *testing.T) {
	ctx := context.Background()
	s := readyService(t)
	ed := &pb.GenerateKey{Algorithm: pb.KeyAlgorithm_KEY_ED25519, Name: "Ann"}
	for _, r := range []*pb.SecretEntry{
		{Kind: pb.SecretKind_SECRET_SSH, Title: "s", Generate: ed},
		{Kind: pb.SecretKind_SECRET_GPG, Title: "g", Generate: ed, Passphrase: "pw"},
		{Kind: pb.SecretKind_SECRET_WEB3, Title: "e", Network: pb.Web3Network_WEB3_EVM, Generate: &pb.GenerateKey{}},
		{Kind: pb.SecretKind_SECRET_WEB3, Title: "w", Network: pb.Web3Network_WEB3_SOLANA, Generate: &pb.GenerateKey{}},
	} {
		en, err := s.PutSecret(ctx, r)
		if err != nil {
			t.Fatalf("%s: %v", r.Title, err)
		}
		if en.PrivateKey != "" || en.Passphrase != "" || en.PublicKey == "" {
			t.Fatalf("%s: the reply must hold the public half only", r.Title)
		}
		open, err := s.GetSecret(ctx, &pb.IdRequest{Id: en.Id})
		if err != nil || strings.TrimSpace(open.PrivateKey) == "" {
			t.Fatalf("%s: not stored: %v", r.Title, err)
		}
		// A stored key is never replaced by a generated one.
		_, err = s.PutSecret(ctx, &pb.SecretEntry{Id: en.Id, Kind: r.Kind, Title: "x", Network: r.Network, Generate: r.Generate})
		if status.Code(err) != codes.InvalidArgument {
			t.Fatalf("%s: replaced: %v", r.Title, err)
		}
	}
	_, err := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_PASSWORD, Title: "p", Generate: ed})
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("password: %v", err)
	}
}
