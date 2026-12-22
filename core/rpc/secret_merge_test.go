package rpc

import (
	"context"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/SelfHold/shard/core/rpc/pb"
)

func TestMergeSecretsRPC(t *testing.T) {
	ctx := context.Background()
	s := readyService(t)
	sv, err := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_SERVER, Title: "box", Url: "10.0.0.1",
		Server: &pb.SecretServer{Auth: pb.ServerAuth_SERVER_AUTH_AGENT}})
	if err != nil {
		t.Fatal(err)
	}
	pw, _ := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_PASSWORD, Title: "Mail", Password: "p",
		ServerId: sv.Id, ServerSet: true})
	totp, _ := s.PutSecret(ctx, &pb.SecretEntry{Kind: pb.SecretKind_SECRET_TOTP, Title: "Mail 2FA", TotpSecret: "JBSWY3DPEHPK3PXP"})
	if pw.ServerId != sv.Id {
		t.Fatalf("link %+v", pw)
	}

	acc, err := s.MergeSecrets(ctx, &pb.MergeSecretsRequest{
		Into:   &pb.SecretEntry{Id: pw.Id, Version: pw.Version, Kind: pb.SecretKind_SECRET_PASSWORD, Title: "Mail", Password: "p"},
		FromId: totp.Id, FromVersion: totp.Version,
	})
	if err != nil || !acc.HasTotp || acc.ServerId != sv.Id || acc.Password != "" {
		t.Fatalf("merged %+v %v", acc, err)
	}
	codes1, _ := s.TotpCodes(ctx, &pb.Empty{})
	if len(codes1.Codes) != 1 || codes1.Codes[0].Id != pw.Id {
		t.Fatalf("codes %+v", codes1.Codes)
	}

	// An edit that does not set the 2FA or the link keeps both.
	ed, err := s.PutSecret(ctx, &pb.SecretEntry{Id: acc.Id, Version: acc.Version, Kind: pb.SecretKind_SECRET_PASSWORD, Title: "Mail", Password: "q"})
	if err != nil || !ed.HasTotp || ed.ServerId != sv.Id {
		t.Fatalf("plain edit %+v %v", ed, err)
	}
	// Setting them empty removes both.
	ed, err = s.PutSecret(ctx, &pb.SecretEntry{Id: ed.Id, Version: ed.Version, Kind: pb.SecretKind_SECRET_PASSWORD, Title: "Mail",
		Password: "q", TotpSet: true, ServerSet: true})
	if err != nil || ed.HasTotp || ed.ServerId != "" {
		t.Fatalf("cleared %+v %v", ed, err)
	}

	// A stale version.
	_, err = s.MergeSecrets(ctx, &pb.MergeSecretsRequest{
		Into:   &pb.SecretEntry{Id: pw.Id, Version: pw.Version, Kind: pb.SecretKind_SECRET_PASSWORD, Title: "Mail"},
		FromId: sv.Id, FromVersion: sv.Version,
	})
	if status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("stale: %v", err)
	}
}
