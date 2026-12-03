package rpc

import (
	"context"
	"errors"
	"testing"

	"github.com/SelfHold/shard/core/rpc/pb"
)

func TestTransfersCancelAndTrim(t *testing.T) {
	var xs transfers
	ctx, tr := xs.begin(context.Background(), pb.Transfer_DOWNLOAD, "big.iso", "/big.iso", 1, 100)
	tr.done.Store(40)
	if l := xs.snapshot(); len(l) != 1 || l[0].State != pb.Transfer_RUNNING || l[0].DoneBytes != 40 || l[0].EndedUnix != 0 {
		t.Fatalf("running: %v", l)
	}
	if xs.cancel("nope") || !xs.cancel(tr.id) {
		t.Fatal("cancel by id")
	}
	<-ctx.Done()
	xs.end(tr, ctx.Err())
	if l := xs.snapshot(); l[0].State != pb.Transfer_CANCELLED || l[0].Error != "" {
		t.Fatalf("cancelled: %v", l[0])
	}
	if xs.cancel(tr.id) {
		t.Fatal("cancelled a finished transfer")
	}

	_, run := xs.begin(context.Background(), pb.Transfer_UPLOAD, "a", "/", 1, 1)
	for i := 0; i < keepFinished+5; i++ {
		_, f := xs.begin(context.Background(), pb.Transfer_UPLOAD, "f", "/", 1, 1)
		xs.end(f, errors.New("storage full"))
	}
	l := xs.snapshot()
	if len(l) != keepFinished+1 {
		t.Fatalf("kept %d", len(l))
	}
	if l[0].State != pb.Transfer_FAILED || l[0].Error != "storage full" || l[len(l)-1].Id != run.id {
		t.Fatalf("order or error: first %v, last %v", l[0], l[len(l)-1])
	}
	xs.clear()
	if l := xs.snapshot(); len(l) != 1 || l[0].Id != run.id {
		t.Fatalf("after clear: %v", l)
	}
}
