package index

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/SelfHold/shard/core/backend"
	"github.com/SelfHold/shard/core/crypto"
)

// Journal reads and writes journal segments. Segment j/<device>/<seq> holds
// a batch of ops of one device; it is encrypted and copied to every
// storage, since it is small and every device needs all of them.
type Journal struct {
	device  string
	key     crypto.Key
	stores  []backend.Store
	minCopy int
	// CacheDir, if set, keeps a local copy of every segment (still
	// encrypted), so a restart reads nothing but listings from storages.
	CacheDir string
	mu       sync.Mutex
	seq      uint64                // last segment written by this device
	loaded   map[string]bool       // segment names already read
	packed   map[string][]seqRange // device → ranges of packs already read
	packTo   uint64                // highest seq of this device's packs seen
	writing  map[string]bool       // own segments whose background writes still run

	// The listing of the last Pull, for Spread (nil once used or stale).
	lastList []listing
	lastGen  uint64
	fillMu   sync.Mutex // one Spread / Replicate at a time

	// Coverage per storage from the last full listing (Pull), so Counts
	// does not list every storage again right after a sync.
	cmu       sync.Mutex
	counted   map[string]int
	countedAt time.Time
	// appends counts this device's segment writes. A listing that spans
	// one is not a snapshot: storages listed after the write show one
	// segment more, and the others would look behind.
	appends uint64
}

// countsFresh is how long Counts trusts the coverage seen by the last listing.
const countsFresh = 2 * time.Minute

func (j *Journal) setCounts(c map[string]int) {
	var own map[string]int
	if c != nil {
		own = make(map[string]int, len(c))
		for id, n := range c {
			own[id] = n
		}
	}
	j.cmu.Lock()
	j.counted, j.countedAt = own, time.Now()
	j.cmu.Unlock()
}

// appendGen returns the number of segment writes so far (see appends).
func (j *Journal) appendGen() uint64 {
	j.cmu.Lock()
	defer j.cmu.Unlock()
	return j.appends
}

// setCountsSince keeps c only if no segment was written since gen;
// otherwise it drops the cached counts so the next Counts lists again.
func (j *Journal) setCountsSince(c map[string]int, gen uint64) bool {
	if j.appendGen() != gen {
		j.setCounts(nil)
		return false
	}
	j.setCounts(c)
	return true
}

type seqRange struct{ from, to uint64 }

func (r seqRange) has(seq uint64) bool { return seq >= r.from && seq <= r.to }

// NewJournal returns a journal for device. A segment write succeeds when it
// reached minCopies storages (use m+1 so that losing m storages keeps it).
func NewJournal(device string, master crypto.Key, stores []backend.Store, minCopies int) *Journal {
	if minCopies < 1 {
		minCopies = 1
	}
	if minCopies > len(stores) {
		minCopies = len(stores)
	}
	return &Journal{
		device:  device,
		key:     master.Derive("journal", nil),
		stores:  stores,
		minCopy: minCopies,
		loaded:  map[string]bool{},
		packed:  map[string][]seqRange{},
		writing: map[string]bool{},
	}
}

func segName(device string, seq uint64) string {
	return fmt.Sprintf("j/%s/%020d", device, seq)
}

// A pack holds the ops of segments from..to of one device (journal
// compaction): one object to read instead of many.
func packName(device string, r seqRange) string {
	return fmt.Sprintf("j/%s/p%020d-%020d", device, r.from, r.to)
}

// parseName returns the device and seq range of a segment or pack name.
func parseName(name string) (dev string, r seqRange, pack bool, ok bool) {
	dev, base := path.Base(path.Dir(name)), path.Base(name)
	if strings.HasPrefix(base, "p") {
		a, b, found := strings.Cut(base[1:], "-")
		from, err1 := strconv.ParseUint(a, 10, 64)
		to, err2 := strconv.ParseUint(b, 10, 64)
		if !found || err1 != nil || err2 != nil || from > to {
			return "", r, false, false
		}
		return dev, seqRange{from, to}, true, true
	}
	seq, err := strconv.ParseUint(base, 10, 64)
	if err != nil {
		return "", r, false, false
	}
	return dev, seqRange{seq, seq}, false, true
}

// Append writes ops as a new segment.
func (j *Journal) Append(ctx context.Context, ops []Op) error {
	if len(ops) == 0 {
		return nil
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.seq == 0 {
		if err := j.findSeq(ctx); err != nil {
			return err
		}
	}
	name := segName(j.device, j.seq+1)
	plain, err := json.Marshal(ops)
	if err != nil {
		return err
	}
	sealed, err := crypto.Seal(j.key, plain, []byte(name))
	if err != nil {
		return err
	}
	// The number is used up even on failure: a partial copy may exist, and a
	// name must never get two different contents. The caller retries the
	// same ops in a new segment; duplicates are dropped by op id.
	j.seq++
	j.loaded[name] = true
	j.writing[name] = true
	j.cachePut(name, sealed)
	j.cmu.Lock()
	j.appends++
	j.cmu.Unlock()

	// Writes go on in the background after the call returns: a slow
	// storage gets its copy later instead of holding up every change.
	bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), backgroundTimeout)
	results := make(chan error, len(j.stores))
	var wg sync.WaitGroup
	for _, s := range j.stores {
		wg.Add(1)
		go func(s backend.Store) {
			defer wg.Done()
			err := backend.PutNew(bg, s, name, sealed)
			if err == nil {
				j.cmu.Lock()
				if _, seen := j.counted[s.ID()]; seen {
					j.counted[s.ID()]++
				}
				j.cmu.Unlock()
			} else {
				err = fmt.Errorf("%s: %w", s.ID(), err)
			}
			results <- err
		}(s)
	}
	go func() {
		wg.Wait()
		cancel()
		j.mu.Lock()
		delete(j.writing, name)
		j.mu.Unlock()
	}()
	ok, done := 0, 0
	var errs []error
	var straggle <-chan time.Time
	for done < len(j.stores) {
		select {
		case err := <-results:
			done++
			if err != nil {
				errs = append(errs, err)
			} else {
				ok++
			}
		case <-straggle:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
		if ok >= j.minCopy && straggle == nil {
			straggle = time.After(straggleWait)
		}
		if ok+len(j.stores)-done < j.minCopy {
			break
		}
	}
	if ok < j.minCopy {
		return fmt.Errorf("journal: segment stored on %d storages, need %d: %w", ok, j.minCopy, errors.Join(errs...))
	}
	return nil
}

// straggleWait is how long a write waits for the remaining storages once
// enough of them have a copy; the rest finish in the background.
const straggleWait = 300 * time.Millisecond

// backgroundTimeout bounds writes that go on after the call returned.
const backgroundTimeout = 5 * time.Minute

// findSeq recovers the last segment number of this device from storages
// and the local copies (a reinstalled device keeps its id and continues
// the numbering). Called with j.mu held.
func (j *Journal) findSeq(ctx context.Context) error {
	// Own segments in the local copies count too: storages that lost the
	// journal must not make this device reuse a segment name.
	for n := range j.loaded {
		if dev, r, _, ok := parseName(n); ok && dev == j.device && r.to > j.seq {
			j.seq = r.to
		}
	}
	var mu sync.Mutex
	reached := 0
	backend.Each(j.stores, func(s backend.Store) {
		names, err := s.List(ctx, "j/"+j.device)
		if err != nil {
			return
		}
		mu.Lock()
		defer mu.Unlock()
		reached++
		for _, n := range names {
			if _, r, _, ok := parseName(n); ok && r.to > j.seq {
				j.seq = r.to
			}
		}
	})
	if reached < j.minCopy {
		return errors.New("journal: too few storages reachable to continue the journal")
	}
	return nil
}

// listing is what one storage holds of the journal.
type listing struct {
	names    []string // every segment and pack name
	complete bool     // every device folder was listed
	err      error    // the storage could not be listed at all
}

// listAll lists the journal on every storage at the same time.
func (j *Journal) listAll(ctx context.Context) []listing {
	out := make([]listing, len(j.stores))
	backend.Limit(len(j.stores), len(j.stores), func(i int) {
		s := j.stores[i]
		devs, err := s.ListDirs(ctx, "j")
		if err != nil {
			out[i].err = fmt.Errorf("%s: %w", s.ID(), err)
			return
		}
		out[i].complete = true
		for _, d := range devs {
			names, err := s.List(ctx, d)
			if err != nil {
				out[i].complete = false
				continue
			}
			out[i].names = append(out[i].names, names...)
		}
	})
	return out
}

// readParallel is how many segments are downloaded at the same time.
const readParallel = 8

// Pull returns ops from segments not read yet, from any device.
func (j *Journal) Pull(ctx context.Context) ([]Op, error) {
	where := map[string][]backend.Store{} // segment → storages that have it
	reached := 0
	var errs []error
	counts := map[string]int{}
	gen := j.appendGen()
	ls := j.listAll(ctx)
	j.mu.Lock()
	j.lastList, j.lastGen = ls, gen
	j.mu.Unlock()
	for i, l := range ls {
		s := j.stores[i]
		if l.err != nil {
			errs = append(errs, l.err)
			continue
		}
		reached++
		byDev := map[string][]string{}
		for _, n := range l.names {
			byDev[path.Dir(n)] = append(byDev[path.Dir(n)], n)
			j.mu.Lock()
			done := j.loaded[n]
			j.mu.Unlock()
			if !done {
				where[n] = append(where[n], s)
			}
		}
		if l.complete {
			cov := 0
			for _, names := range byDev {
				cov += coverage(names)
			}
			counts[s.ID()] = cov
		}
	}
	j.setCountsSince(counts, gen)
	if reached == 0 && len(j.stores) > 0 {
		return nil, fmt.Errorf("journal: no storage reachable: %w", errors.Join(errs...))
	}
	var packs, segs []string
	for n := range where {
		if _, _, pack, ok := parseName(n); ok && pack {
			packs = append(packs, n)
		} else if ok {
			segs = append(segs, n)
		}
	}
	var mu sync.Mutex
	var out []Op
	read := func(names []string) {
		backend.Limit(len(names), readParallel, func(i int) {
			n := names[i]
			dev, r, pack, _ := parseName(n)
			if !pack && j.covered(dev, r.from) {
				j.mu.Lock()
				j.loaded[n] = true
				j.mu.Unlock()
				return
			}
			ops, err := j.read(ctx, n, where[n])
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				errs = append(errs, err)
				return
			}
			j.mu.Lock()
			j.loaded[n] = true
			if pack {
				j.packed[dev] = append(j.packed[dev], r)
				if dev == j.device && r.to > j.packTo {
					j.packTo = r.to
				}
			}
			j.mu.Unlock()
			out = append(out, ops...)
		})
	}
	// Packs first: segments a pack already covers are not downloaded.
	read(packs)
	read(segs)
	if len(out) == 0 && len(errs) > 0 && reached == 0 {
		return nil, errors.Join(errs...)
	}
	return out, nil
}

func (j *Journal) covered(dev string, seq uint64) bool {
	j.mu.Lock()
	defer j.mu.Unlock()
	for _, r := range j.packed[dev] {
		if r.has(seq) {
			return true
		}
	}
	return false
}

func (j *Journal) read(ctx context.Context, name string, from []backend.Store) ([]Op, error) {
	if sealed := j.cacheGet(name); sealed != nil {
		if ops, err := j.decode(name, sealed); err == nil {
			return ops, nil
		}
	}
	var errs []error
	for _, s := range backend.Fastest(from) {
		sealed, err := s.Get(ctx, name)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		ops, err := j.decode(name, sealed)
		if err != nil {
			errs = append(errs, fmt.Errorf("on %s: %w", s.ID(), err))
			continue
		}
		j.cachePut(name, sealed)
		return ops, nil
	}
	return nil, fmt.Errorf("journal: read %s: %w", name, errors.Join(errs...))
}

func (j *Journal) decode(name string, sealed []byte) ([]Op, error) {
	plain, err := crypto.Open(j.key, sealed, []byte(name))
	if err != nil {
		return nil, fmt.Errorf("%s: %w", name, err)
	}
	var ops []Op
	if err := json.Unmarshal(plain, &ops); err != nil {
		return nil, err
	}
	dev := path.Base(path.Dir(name))
	for _, o := range ops {
		if o.Device != dev {
			return nil, fmt.Errorf("journal: %s contains ops of another device", name)
		}
	}
	return ops, nil
}

func (j *Journal) cachePath(name string) string {
	return filepath.Join(j.CacheDir, filepath.FromSlash(name))
}

func (j *Journal) cacheGet(name string) []byte {
	if j.CacheDir == "" {
		return nil
	}
	d, _ := os.ReadFile(j.cachePath(name))
	return d
}

func (j *Journal) cachePut(name string, sealed []byte) {
	if j.CacheDir == "" {
		return
	}
	// Written atomically: the local copy may be the last one of the safe.
	p := j.cachePath(name)
	if os.MkdirAll(filepath.Dir(p), 0o700) != nil {
		return
	}
	tmp, err := os.CreateTemp(filepath.Dir(p), ".tmp-*")
	if err != nil {
		return
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(sealed)
	if err == nil {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil && cerr == nil {
		_ = os.Rename(tmp.Name(), p)
	}
}

// Replicate copies segments to storages that miss them (after an outage or
// when a storage was added). It returns how many copies were made. Every
// storage must be listed completely (Repair); Spread is the lenient form.
func (j *Journal) Replicate(ctx context.Context) (int, error) {
	defer j.setCounts(nil) // copies change coverage: list again next time
	ls := j.listAll(ctx)
	for i, l := range ls {
		if l.err != nil {
			return 0, l.err
		}
		if !l.complete {
			return 0, fmt.Errorf("journal: %s could not be listed completely", j.stores[i].ID())
		}
	}
	return j.fill(ctx, ls)
}

// Spread gives every reachable storage the journal objects it misses, from
// the listing of the last Pull (no listing of its own). The journal holds
// the whole password safe, so every storage keeps all of it, not shards.
// Objects only this device still has (in its local copies) are uploaded
// too: a vault whose storages all lost the journal gets it back from here.
// It does nothing when this device wrote a segment since that listing.
func (j *Journal) Spread(ctx context.Context) (int, error) {
	j.mu.Lock()
	ls, gen := j.lastList, j.lastGen
	j.lastList = nil
	j.mu.Unlock()
	if ls == nil || j.appendGen() != gen {
		return 0, nil
	}
	n, err := j.fill(ctx, ls)
	if n > 0 {
		j.setCounts(nil)
	}
	return n, err
}

// fill copies to each completely listed storage the packs and segments it
// lacks: those other storages have and those in the local copies. Segments
// a pack covers are left out (the owner removes them), and so are this
// device's segments whose first writes are still running.
func (j *Journal) fill(ctx context.Context, ls []listing) (int, error) {
	j.fillMu.Lock()
	defer j.fillMu.Unlock()
	has := map[string]map[string]bool{} // name → ids of storages holding it
	for i, l := range ls {
		if l.err != nil {
			continue
		}
		for _, n := range l.names {
			if has[n] == nil {
				has[n] = map[string]bool{}
			}
			has[n][j.stores[i].ID()] = true
		}
	}
	j.mu.Lock()
	local := map[string]bool{}
	if j.CacheDir != "" {
		for n := range j.loaded {
			local[n] = true
		}
	}
	packs := map[string][]seqRange{}
	for dev, rs := range j.packed {
		packs[dev] = append(packs[dev], rs...)
	}
	writing := make(map[string]bool, len(j.writing))
	for n := range j.writing {
		writing[n] = true
	}
	j.mu.Unlock()
	for n := range local {
		if has[n] == nil {
			has[n] = map[string]bool{}
		}
	}
	for n := range has {
		if dev, r, pack, ok := parseName(n); ok && pack {
			packs[dev] = append(packs[dev], r)
		}
	}
	type job struct {
		name string
		to   []backend.Store
	}
	var todo []job
	for n, ids := range has {
		dev, r, pack, ok := parseName(n)
		if !ok || writing[n] {
			continue
		}
		if !pack && slices.ContainsFunc(packs[dev], func(p seqRange) bool { return p.has(r.from) }) {
			continue
		}
		var to []backend.Store
		for i, l := range ls {
			if l.err == nil && l.complete && !ids[j.stores[i].ID()] {
				to = append(to, j.stores[i])
			}
		}
		if len(to) > 0 {
			todo = append(todo, job{n, to})
		}
	}
	sort.Slice(todo, func(a, b int) bool { return todo[a].name < todo[b].name })
	var mu sync.Mutex
	copies := 0
	var errs []error
	backend.Limit(len(todo), readParallel, func(i int) {
		name := todo[i].name
		data := j.source(ctx, name, local[name], has[name])
		if data == nil {
			return
		}
		backend.Each(todo[i].to, func(s backend.Store) {
			err := backend.PutNew(ctx, s, name, data)
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				errs = append(errs, fmt.Errorf("%s: %w", s.ID(), err))
			} else {
				copies++
			}
		})
	})
	return copies, errors.Join(errs...)
}

// source returns the sealed bytes of a journal object, checked to open:
// the local copy if there is one, else a storage's copy.
func (j *Journal) source(ctx context.Context, name string, local bool, on map[string]bool) []byte {
	if local {
		if d := j.cacheGet(name); d != nil {
			if _, err := j.decode(name, d); err == nil {
				return d
			}
		}
	}
	var from []backend.Store
	for _, s := range j.stores {
		if on[s.ID()] {
			from = append(from, s)
		}
	}
	for _, s := range backend.Fastest(from) {
		if d, err := s.Get(ctx, name); err == nil {
			if _, err := j.decode(name, d); err == nil {
				j.cachePut(name, d)
				return d
			}
		}
	}
	return nil
}

// LoadCached returns the ops of every journal object in the local copies
// (CacheDir) and marks them read, so the index is complete without any
// storage: the password safe stays readable when every storage is gone.
// A copy that does not open is skipped (Pull downloads it again).
func (j *Journal) LoadCached() []Op {
	if j.CacheDir == "" {
		return nil
	}
	var names []string
	root := filepath.Join(j.CacheDir, "j")
	_ = filepath.WalkDir(root, func(p string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || strings.HasPrefix(d.Name(), ".") {
			return nil
		}
		rel, err := filepath.Rel(j.CacheDir, p)
		if err == nil {
			names = append(names, filepath.ToSlash(rel))
		}
		return nil
	})
	sort.Strings(names)
	var out []Op
	j.mu.Lock()
	defer j.mu.Unlock()
	for _, n := range names {
		dev, r, pack, ok := parseName(n)
		if !ok || j.loaded[n] {
			continue
		}
		ops, err := j.decode(n, j.cacheGet(n))
		if err != nil {
			continue
		}
		j.loaded[n] = true
		if pack {
			j.packed[dev] = append(j.packed[dev], r)
			if dev == j.device && r.to > j.packTo {
				j.packTo = r.to
			}
		}
		out = append(out, ops...)
	}
	return out
}

// Counts returns how many journal segments each reachable storage covers
// (a pack counts for every segment in it). A storage covering fewer than
// the others is behind (new, or lost data).
//
// Right after a Pull it answers from that Pull's listing (kept countsFresh),
// so a status check does not list slow storages a second time.
func (j *Journal) Counts(ctx context.Context) map[string]int {
	j.cmu.Lock()
	if j.counted != nil && time.Since(j.countedAt) < countsFresh {
		out := make(map[string]int, len(j.counted))
		for id, n := range j.counted {
			out[id] = n
		}
		j.cmu.Unlock()
		return out
	}
	j.cmu.Unlock()
	// A write during the listing skews it; list again (a few times at most).
	for try := 0; ; try++ {
		gen := j.appendGen()
		out := j.listCounts(ctx)
		if j.setCountsSince(out, gen) || try == 2 || ctx.Err() != nil {
			return out
		}
	}
}

// listCounts lists every storage in parallel and returns its coverage.
func (j *Journal) listCounts(ctx context.Context) map[string]int {
	out := map[string]int{}
	var mu sync.Mutex
	var wg sync.WaitGroup
	for _, s := range j.stores {
		wg.Add(1)
		go func(s backend.Store) {
			defer wg.Done()
			devs, err := s.ListDirs(ctx, "j")
			if err != nil {
				return
			}
			n := 0
			for _, d := range devs {
				names, err := s.List(ctx, d)
				if err != nil {
					return
				}
				n += coverage(names)
			}
			mu.Lock()
			out[s.ID()] = n
			mu.Unlock()
		}(s)
	}
	wg.Wait()
	return out
}

// coverage counts the distinct segment numbers names of one device cover.
// Overlapping packs and duplicate names (Drive and Mega allow two objects
// with one name) count once.
func coverage(names []string) int {
	var rs []seqRange
	for _, n := range names {
		if _, r, pack, ok := parseName(n); ok {
			if !pack {
				r.to = r.from
			}
			rs = append(rs, r)
		}
	}
	sort.Slice(rs, func(a, b int) bool { return rs[a].from < rs[b].from })
	n := 0
	var cur seqRange
	for i, r := range rs {
		if i > 0 && r.from <= cur.to+1 {
			cur.to = max(cur.to, r.to)
			continue
		}
		if i > 0 {
			n += int(cur.to - cur.from + 1)
		}
		cur = r
	}
	if len(rs) > 0 {
		n += int(cur.to - cur.from + 1)
	}
	return n
}

// Compact packs this device's segments into one object once at least min
// of them are not packed yet, and removes segments a pack covers. Only the
// owner rewrites its journal. Every segment that was written successfully
// is on minCopies storages, so with all but minCopies-1 storages reachable
// the pack is complete. Without cleanup it does nothing (not even a
// listing) while fewer than min segments were written since the last pack.
//
// Writing the pack holds the journal lock, removing segments does not: a
// slow or throttled storage takes minutes for them, and every change of the
// vault waits for that lock in Append. It is safe without it: a pack on the
// storage covers what is removed, and new segments are numbered after it.
func (j *Journal) Compact(ctx context.Context, min int, cleanup bool) (int, error) {
	listed, made, err := j.pack(ctx, min, cleanup)
	if err != nil {
		return 0, err
	}
	j.dropPacked(ctx, listed)
	return made, nil
}

// pack is the first half of Compact. It returns the names of this device's
// journal on each reachable storage (nil: nothing to clean up) and how many
// packs it made.
func (j *Journal) pack(ctx context.Context, min int, cleanup bool) (map[string][]string, int, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.seq == 0 {
		if err := j.findSeq(ctx); err != nil {
			return nil, 0, err
		}
	}
	if !cleanup && j.seq-j.packTo < uint64(min) {
		return nil, 0, nil // call Pull first so packTo is known
	}
	dir := "j/" + j.device
	listed := map[string][]string{} // store id → own names
	where := map[string][]backend.Store{}
	var lmu sync.Mutex
	backend.Each(j.stores, func(s backend.Store) {
		names, err := s.List(ctx, dir)
		if err != nil {
			return
		}
		lmu.Lock()
		defer lmu.Unlock()
		listed[s.ID()] = names
		for _, n := range names {
			where[n] = append(where[n], s)
		}
	})
	if len(listed) < len(j.stores)-j.minCopy+1 {
		return nil, 0, errors.New("journal: too few storages reachable to compact")
	}
	var packs []seqRange
	for n := range where {
		if _, r, pack, ok := parseName(n); ok && pack {
			packs = append(packs, r)
			if r.to > j.packTo {
				j.packTo = r.to
			}
		}
	}
	in := func(seq uint64) bool {
		for _, r := range packs {
			if r.has(seq) {
				return true
			}
		}
		return false
	}
	var loose []string
	for n := range where {
		if _, r, pack, ok := parseName(n); ok && !pack && !in(r.from) {
			loose = append(loose, n)
		}
	}
	sort.Strings(loose)
	made := 0
	if len(loose) >= min {
		parts := make([][]Op, len(loose))
		rerrs := make([]error, len(loose))
		backend.Limit(len(loose), readParallel, func(i int) {
			parts[i], rerrs[i] = j.read(ctx, loose[i], where[loose[i]])
		})
		var ops []Op
		for i := range loose {
			if rerrs[i] != nil {
				return nil, 0, rerrs[i] // never pack over a segment we could not read
			}
			ops = append(ops, parts[i]...)
		}
		_, first, _, _ := parseName(loose[0])
		_, last, _, _ := parseName(loose[len(loose)-1])
		r := seqRange{first.from, last.to}
		name := packName(j.device, r)
		plain, err := json.Marshal(ops)
		if err != nil {
			return nil, 0, err
		}
		sealed, err := crypto.Seal(j.key, plain, []byte(name))
		if err != nil {
			return nil, 0, err
		}
		ok := 0
		backend.Each(j.stores, func(s backend.Store) {
			lmu.Lock()
			_, reached := listed[s.ID()]
			lmu.Unlock()
			if !reached {
				return
			}
			if err := backend.PutNew(ctx, s, name, sealed); err == nil {
				lmu.Lock()
				ok++
				listed[s.ID()] = append(listed[s.ID()], name)
				lmu.Unlock()
			}
		})
		if ok < j.minCopy {
			return nil, 0, fmt.Errorf("journal: pack stored on %d storages, need %d", ok, j.minCopy)
		}
		j.cachePut(name, sealed)
		j.loaded[name] = true
		j.packed[j.device] = append(j.packed[j.device], r)
		j.packTo = r.to
		made = 1
	}
	return listed, made, nil
}

// dropPacked removes the listed segments that a pack on the same storage
// covers. A failed delete is left to the next cleanup.
func (j *Journal) dropPacked(ctx context.Context, listed map[string][]string) {
	backend.Each(j.stores, func(s backend.Store) {
		names := listed[s.ID()]
		var have []seqRange
		for _, n := range names {
			if _, r, pack, ok := parseName(n); ok && pack {
				have = append(have, r)
			}
		}
		for _, n := range names {
			_, r, pack, ok := parseName(n)
			if !ok || pack {
				continue
			}
			for _, p := range have {
				if p.has(r.from) {
					_ = s.Delete(ctx, n)
					break
				}
			}
		}
	})
}
