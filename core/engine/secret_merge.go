package engine

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"time"

	"github.com/SelfHold/shard/core/index"
	"github.com/SelfHold/shard/core/secrets"
)

// ErrSecretChanged: an entry of a merge changed or went away after the
// caller opened it; nothing was written. Open both again and retry.
var ErrSecretChanged = errors.New("secrets: an entry changed meanwhile")

// MergeSecrets joins the entry fromID into the password intoID, both at
// the versions the caller opened, in one commit:
//   - another password, or a 2FA entry, is folded in and removed. m and d
//     are the fields the user settled on (the editor's view of intoID).
//     A nil d.TOTP takes the codes of fromID, if it has any. What the
//     user does not see is united, intoID's winning: what a browser keeps
//     with a login, the labels of apps, and the server link;
//   - a server stays: intoID is linked to it (m.ServerID) and m, d are
//     saved as they are.
//
// It returns the saved intoID without its secrets.
func (e *Engine) MergeSecrets(ctx context.Context, intoID, intoVersion string, m secrets.Meta, d secrets.Data,
	fromID, fromVersion string) (secrets.Entry, error) {
	e.loginMu.Lock()
	defer e.loginMu.Unlock()
	if intoID == "" || fromID == "" || intoID == fromID {
		return secrets.Entry{}, fmt.Errorf("%w: two different entries are needed", secrets.ErrInvalid)
	}
	into, err := e.mergeSide(intoID, intoVersion)
	if err != nil {
		return secrets.Entry{}, err
	}
	from, err := e.mergeSide(fromID, fromVersion)
	if err != nil {
		return secrets.Entry{}, err
	}
	if into.Kind != secrets.KindPassword || m.Kind != secrets.KindPassword {
		return secrets.Entry{}, fmt.Errorf("%w: entries are merged into a password", secrets.ErrInvalid)
	}
	now := time.Now().UTC()
	m.Created, m.Updated = into.Created, now
	if from.Created.Before(m.Created) && from.Kind != secrets.KindServer {
		m.Created = from.Created // the account is as old as its oldest part
	}
	keepLoginFields(&m, &d, into, now)
	drop := true
	switch from.Kind {
	case secrets.KindServer:
		m.ServerID, drop = from.ID, false
	case secrets.KindTOTP:
		if d.TOTP == nil {
			d.TOTP, d.RecoveryCodes = from.Data.TOTP, from.Data.RecoveryCodes
		}
	case secrets.KindPassword:
		if d.TOTP == nil && from.Data.TOTP != nil {
			d.TOTP, d.RecoveryCodes = from.Data.TOTP, from.Data.RecoveryCodes
		}
		if m.ServerID == "" {
			m.ServerID = from.ServerID
		}
		if m.Login == nil && from.Login != nil {
			lm := *from.Login
			m.Login = &lm
		}
		d.Extra = united(d.Extra, from.Data.Extra)
		m.Labels = united(m.Labels, from.Labels)
	default:
		return secrets.Entry{}, fmt.Errorf("%w: a %s cannot be merged into a password", secrets.ErrInvalid, from.Kind)
	}
	m.ServerID = e.view().serverID(m.ServerID)
	if err := secrets.Prepare(&m, &d); err != nil {
		return secrets.Entry{}, err
	}
	ch, err := e.secretKeys().SealEntry(intoID, m, d)
	if err != nil {
		return secrets.Entry{}, err
	}
	ops := []index.Op{{Kind: index.OpSecret, Path: "/", Parent: into.Version, Secret: ch}}
	if drop {
		ops = append(ops, index.Op{Kind: index.OpSecret, Path: "/", Parent: from.Version,
			Secret: &index.SecretChange{ID: fromID, Deleted: true}})
	}
	if err := e.commit(ctx, ops); err != nil {
		return secrets.Entry{}, err
	}
	return secrets.Entry{ID: intoID, Version: ops[0].ID(), Device: ops[0].Device, Meta: m}, nil
}

// mergeSide opens one entry of a merge, which must still be at version.
func (e *Engine) mergeSide(id, version string) (secrets.Entry, error) {
	s, ok := e.idx.Secret(id)
	if !ok || s.Group {
		return secrets.Entry{}, fmt.Errorf("%s: %w", id, ErrSecretChanged)
	}
	if version != "" && s.VersionID != version {
		return secrets.Entry{}, ErrSecretChanged
	}
	en, err := e.secretKeys().OpenEntry(s, true)
	if err != nil {
		return secrets.Entry{}, err
	}
	if en.Kind == secrets.KindNeverSave {
		return secrets.Entry{}, fmt.Errorf("%s: %w", id, ErrNotFound)
	}
	return en, nil
}

// united is a with the keys of b it lacks; nil when both are empty.
func united[V any](a, b map[string]V) map[string]V {
	if len(b) == 0 {
		return a
	}
	out := maps.Clone(b)
	maps.Copy(out, a)
	return out
}
