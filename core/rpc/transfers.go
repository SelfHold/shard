package rpc

import (
	"context"
	"errors"
	"io"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/SelfHold/shard/core/rpc/pb"
)

// keepFinished is how many finished transfers the list keeps.
const keepFinished = 20

// transfers lists the uploads and downloads asked for through this
// service, so the app can show what runs and how each one ended.
// The zero value is ready to use.
type transfers struct {
	mu   sync.Mutex
	seq  uint64
	list []*transfer // oldest first
}

type transfer struct {
	id      string
	kind    pb.Transfer_Kind
	name    string
	path    string
	files   int32
	started time.Time
	cancel  context.CancelFunc

	done, total atomic.Int64

	// Under transfers.mu.
	state pb.Transfer_State
	ended time.Time
	err   string
}

// begin adds a running transfer. The returned context is cancelled by
// cancel(id); pass it to the work.
func (t *transfers) begin(ctx context.Context, kind pb.Transfer_Kind, name, path string, files int32, total int64) (context.Context, *transfer) {
	ctx, cancel := context.WithCancel(ctx)
	t.mu.Lock()
	defer t.mu.Unlock()
	t.seq++
	tr := &transfer{
		id: strconv.FormatUint(t.seq, 10), kind: kind, name: name, path: path, files: files,
		started: time.Now(), cancel: cancel, state: pb.Transfer_RUNNING,
	}
	tr.total.Store(total)
	t.list = append(t.list, tr)
	t.trim()
	return ctx, tr
}

// end records how tr ended.
func (t *transfers) end(tr *transfer, err error) {
	tr.cancel()
	t.mu.Lock()
	defer t.mu.Unlock()
	tr.ended = time.Now()
	switch {
	case err == nil:
		tr.state = pb.Transfer_DONE
		if d := tr.done.Load(); d > tr.total.Load() {
			tr.total.Store(d)
		}
		tr.done.Store(tr.total.Load())
	case errors.Is(err, context.Canceled):
		tr.state = pb.Transfer_CANCELLED
	default:
		tr.state = pb.Transfer_FAILED
		tr.err = err.Error()
	}
	t.trim()
}

// cancel stops a running transfer; false if there is none with id.
func (t *transfers) cancel(id string) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	for _, tr := range t.list {
		if tr.id == id && tr.state == pb.Transfer_RUNNING {
			tr.cancel()
			return true
		}
	}
	return false
}

// clear forgets the finished transfers.
func (t *transfers) clear() {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.list = running(t.list)
}

// trim drops the oldest finished transfers beyond keepFinished.
func (t *transfers) trim() {
	n := len(t.list) - len(running(t.list))
	if n <= keepFinished {
		return
	}
	out := t.list[:0]
	for _, tr := range t.list {
		if tr.state != pb.Transfer_RUNNING && n > keepFinished {
			n--
			continue
		}
		out = append(out, tr)
	}
	t.list = out
}

func running(list []*transfer) []*transfer {
	var out []*transfer
	for _, tr := range list {
		if tr.state == pb.Transfer_RUNNING {
			out = append(out, tr)
		}
	}
	return out
}

// snapshot is the list for the app, newest first.
func (t *transfers) snapshot() []*pb.Transfer {
	t.mu.Lock()
	defer t.mu.Unlock()
	out := make([]*pb.Transfer, 0, len(t.list))
	for i := len(t.list) - 1; i >= 0; i-- {
		tr := t.list[i]
		p := &pb.Transfer{
			Id: tr.id, Kind: tr.kind, State: tr.state, Name: tr.name, Path: tr.path, Files: tr.files,
			TotalBytes: tr.total.Load(), DoneBytes: tr.done.Load(), StartedUnix: tr.started.Unix(), Error: tr.err,
		}
		if !tr.ended.IsZero() {
			p.EndedUnix = tr.ended.Unix()
		}
		out = append(out, p)
	}
	return out
}

// countingReader adds what is read to n.
type countingReader struct {
	r io.ReadCloser
	n *atomic.Int64
}

func (c countingReader) Read(p []byte) (int, error) {
	k, err := c.r.Read(p)
	c.n.Add(int64(k))
	return k, err
}

func (c countingReader) Close() error { return c.r.Close() }
