package rpc

import (
	"context"
	"errors"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/SelfHold/shard/core/keyinstall"
	"github.com/SelfHold/shard/core/rpc/pb"
	"github.com/SelfHold/shard/core/secrets"
)

// InstallKey puts an SSH or GPG key or a VPN of the safe into this computer. It
// only reads the safe, so it works from the device's copy too.
func (s *Service) InstallKey(ctx context.Context, r *pb.InstallKeyRequest) (*pb.InstallKeyReply, error) {
	if s.Platform == "android" || s.Platform == "ios" {
		return nil, status.Error(codes.Unimplemented, "keys can be installed on a computer only")
	}
	e, err := s.safe()
	if err != nil {
		return nil, err
	}
	en, err := e.OpenSecret(r.Id)
	if err != nil {
		return nil, toStatus(err)
	}
	var res keyinstall.Result
	switch en.Kind {
	case secrets.KindSSH:
		res, err = s.KeyTarget.SSH(r.FileName, en.Data.PrivateKey, en.PublicKey)
	case secrets.KindGPG:
		res, err = s.KeyTarget.GPG(ctx, en.Data.PrivateKey, en.Fingerprint)
	case secrets.KindVPN:
		res, err = s.KeyTarget.VPN(ctx, r.FileName, en.Data.Config, en.Username)
	default:
		return nil, status.Error(codes.InvalidArgument, "only SSH and GPG keys and VPNs can be installed")
	}
	if errors.Is(err, keyinstall.ErrNoGPG) || errors.Is(err, keyinstall.ErrNoNM) || errors.Is(err, keyinstall.ErrNotHere) {
		return nil, status.Error(codes.FailedPrecondition, err.Error())
	}
	if err != nil {
		return nil, toStatus(err)
	}
	return &pb.InstallKeyReply{Where: res.Where, Already: res.Already}, nil
}
