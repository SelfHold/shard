package index

import (
	"context"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/SelfHold/shard/core/backend"
	"github.com/SelfHold/shard/core/crypto"
)

// stuckDelete is a storage whose deletes hang until release is closed.
type stuckDelete struct {
	*backend.MemStore
	once    sync.Once
	started chan struct{}
	release chan struct{}
}

func (s *stuckDelete) Delete(ctx context.Context, name string) error {
	s.once.Do(func() { close(s.started) })
	<-s.release
	return s.MemStore.Delete(ctx, name)
}

// Removing packed segments from a slow storage must not hold up writes:
// every change of the vault, also a login an app saves, goes through Append.
func TestCompactCleanupDoesNotBlockAppend(t *testing.T) {
	ctx := context.Background()
	key, _ := crypto.NewKey()
	slow := &stuckDelete{MemStore: backend.NewMemStore("s1"), started: make(chan struct{}), release: make(chan struct{})}
	ja := NewJournal("A", key, []backend.Store{slow, backend.NewMemStore("s2"), backend.NewMemStore("s3")}, 2)
	a := &device{id: "A", x: New()}
	for i := 0; i < 5; i++ {
		if err := ja.Append(ctx, []Op{a.op(OpPut, fmt.Sprintf("/f%d", i), 1)}); err != nil {
			t.Fatal(err)
		}
	}
	compacted := make(chan error, 1)
	go func() {
		n, err := ja.Compact(ctx, 5, false)
		if err == nil && n != 1 {
			err = fmt.Errorf("made %d packs, want 1", n)
		}
		compacted <- err
	}()
	var release sync.Once
	free := func() { release.Do(func() { close(slow.release) }) }
	defer free()
	select {
	case <-slow.started:
	case <-time.After(5 * time.Second):
		t.Fatal("the cleanup did not start")
	}

	op := a.op(OpPut, "/during", 1)
	appended := make(chan error, 1)
	go func() { appended <- ja.Append(ctx, []Op{op}) }()
	select {
	case err := <-appended:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Append waits for the cleanup")
	}
	free()
	if err := <-compacted; err != nil {
		t.Fatal(err)
	}
	// The segment written meanwhile survived the cleanup.
	jb := NewJournal("B", key, []backend.Store{slow.MemStore}, 1)
	ops, err := jb.Pull(ctx)
	if err != nil {
		t.Fatal(err)
	}
	x := New()
	x.Add(ops...)
	if n := len(x.List("/")); n != 6 {
		t.Fatalf("%d entries after the cleanup, want 6", n)
	}
}
