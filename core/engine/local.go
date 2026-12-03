package engine

import (
	"context"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"github.com/SelfHold/shard/core/index"
)

// LocalUploads walks local files and directories and returns uploads that
// place them under remoteDir (a directory keeps its own name).
func LocalUploads(localPaths []string, remoteDir string) ([]Upload, error) {
	dst := index.Clean(remoteDir)
	var ups []Upload
	for _, src := range localPaths {
		base := filepath.Dir(filepath.Clean(src))
		err := filepath.WalkDir(src, func(p string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() {
				return err
			}
			info, err := d.Info()
			if err != nil {
				return err
			}
			if !info.Mode().IsRegular() {
				return nil
			}
			rel, err := filepath.Rel(base, p)
			if err != nil {
				return err
			}
			local := p
			ups = append(ups, Upload{
				Path:    path.Join(dst, filepath.ToSlash(rel)),
				ModTime: info.ModTime(),
				Mode:    uint32(info.Mode().Perm()),
				Size:    info.Size(),
				Open:    func() (io.ReadCloser, error) { return os.Open(local) },
			})
			return nil
		})
		if err != nil {
			return nil, err
		}
	}
	sort.Slice(ups, func(i, j int) bool { return ups[i].Path < ups[j].Path })
	return ups, nil
}

// Download writes a file or a directory tree to local. If local is an
// existing directory, the item is placed inside it.
func (e *Engine) Download(ctx context.Context, remote, local string) error {
	return e.DownloadProgress(ctx, remote, local, nil)
}

// DownloadProgress is Download that reports progress: first (0, total),
// then the bytes written so far. progress may be nil.
func (e *Engine) DownloadProgress(ctx context.Context, remote, local string, progress func(done, total int64)) error {
	en, err := e.Stat(remote)
	if err != nil {
		return err
	}
	if st, err := os.Stat(local); err == nil && st.IsDir() {
		local = filepath.Join(local, en.Name())
	}
	files := []index.Entry{en}
	prefix := ""
	if en.Dir {
		files = nil
		prefix = strings.TrimSuffix(en.Path, "/") + "/"
		e.idx.Walk(func(c index.Entry) {
			if strings.HasPrefix(c.Path, prefix) {
				files = append(files, c)
			}
		})
		if err := os.MkdirAll(local, 0o755); err != nil {
			return err
		}
	}
	var total int64
	for _, f := range files {
		if !f.Dir && f.Version != nil {
			total += f.Version.Size
		}
	}
	var done int64
	report := func(n int64) {
		done += n
		if progress != nil {
			progress(done, total)
		}
	}
	report(0)
	for _, f := range files {
		dst := local
		if en.Dir {
			dst = filepath.Join(local, filepath.FromSlash(strings.TrimPrefix(f.Path, prefix)))
		}
		if f.Dir {
			err = os.MkdirAll(dst, 0o755)
		} else {
			err = e.downloadFile(ctx, f, dst, report)
		}
		if err != nil {
			return err
		}
	}
	return nil
}

func (e *Engine) downloadFile(ctx context.Context, en index.Entry, local string, report func(int64)) error {
	f, err := e.OpenFile(ctx, en.Path)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(local), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(local), ".shard-download-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := f.WriteTo(&countingWriter{w: tmp, ctx: ctx, add: report}); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp.Name(), local); err != nil {
		return err
	}
	return os.Chtimes(local, en.Version.ModTime, en.Version.ModTime)
}

// countingWriter reports what is written and stops once ctx is done.
type countingWriter struct {
	w   io.Writer
	ctx context.Context
	add func(int64)
}

func (c *countingWriter) Write(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := c.w.Write(p)
	c.add(int64(n))
	return n, err
}

// CacheBytes is the size of the local blob cache.
func (e *Engine) CacheBytes() int64 { return e.cache.Size() }
