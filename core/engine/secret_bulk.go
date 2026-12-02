package engine

import (
	"context"
	"fmt"
	"time"

	"github.com/SelfHold/shard/core/index"
	"github.com/SelfHold/shard/core/secrets"
)

// MoveSecrets puts entries into group ("" = none) in one commit and
// returns how many changed. Ids without an entry (deleted meanwhile) and
// entries already in the group are skipped. If an entry cannot be opened,
// nothing is moved.
func (e *Engine) MoveSecrets(ctx context.Context, ids []string, group string) (int, error) {
	e.loginMu.Lock()
	defer e.loginMu.Unlock()
	if group != "" {
		if g, ok := e.idx.Secret(group); !ok || !g.Group {
			return 0, fmt.Errorf("group %s: %w", group, ErrNotFound)
		}
	}
	k := e.secretKeys()
	now := time.Now().UTC()
	var ops []index.Op
	for _, s := range e.pickedEntries(ids) {
		en, err := k.OpenEntry(s, false)
		if err != nil {
			return 0, err
		}
		if en.Kind == secrets.KindNeverSave || en.Group == group {
			continue
		}
		if en, err = k.OpenEntry(s, true); err != nil {
			return 0, err
		}
		en.Group, en.Updated = group, now
		ch, err := k.SealEntry(s.ID, en.Meta, *en.Data)
		if err != nil {
			return 0, err
		}
		ops = append(ops, index.Op{Kind: index.OpSecret, Path: "/", Parent: s.VersionID, Secret: ch})
	}
	return e.commitBulk(ctx, ops)
}

// DeleteSecrets removes entries in one commit and returns how many were
// removed. Ids without an entry and ids of groups are skipped.
func (e *Engine) DeleteSecrets(ctx context.Context, ids []string) (int, error) {
	e.loginMu.Lock()
	defer e.loginMu.Unlock()
	k := e.secretKeys()
	var ops []index.Op
	for _, s := range e.pickedEntries(ids) {
		if en, err := k.OpenEntry(s, false); err == nil && en.Kind == secrets.KindNeverSave {
			continue // not listed in the safe
		}
		ops = append(ops, index.Op{Kind: index.OpSecret, Path: "/", Parent: s.VersionID,
			Secret: &index.SecretChange{ID: s.ID, Deleted: true}})
	}
	return e.commitBulk(ctx, ops)
}

// pickedEntries returns the entries with ids, each once, without groups.
func (e *Engine) pickedEntries(ids []string) []index.Secret {
	var out []index.Secret
	seen := map[string]bool{}
	for _, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		if s, ok := e.idx.Secret(id); ok && !s.Group {
			out = append(out, s)
		}
	}
	return out
}

func (e *Engine) commitBulk(ctx context.Context, ops []index.Op) (int, error) {
	if len(ops) == 0 {
		return 0, nil
	}
	if err := e.commit(ctx, ops); err != nil {
		return 0, err
	}
	return len(ops), nil
}
