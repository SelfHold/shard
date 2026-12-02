// Package keyinstall puts keys of the password safe into the system: SSH
// keys as files in ~/.ssh, GPG keys into gpg's keyring and gpg-agent, VPN
// configurations into NetworkManager or for awg-quick.
// It is for desktops; it never replaces a file with other content.
package keyinstall

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/SelfHold/shard/core/secrets"
)

// Result of an installation.
type Result struct {
	Where   string // the private key's file, or gpg's home
	Already bool   // it was there already
}

// Target is where keys go. The zero value is the user's own system.
type Target struct {
	SSHDir  string // "" = ~/.ssh
	GPGHome string // "" = gpg's default
	NMCLI   string // "" = nmcli from PATH
	// AmneziaWG: "" = /etc/amnezia/amneziawg and the programs from PATH.
	AWGDir, AWGQuick, Pkexec string
}

// Names ssh and sshd read for other things.
var reserved = map[string]bool{
	"config": true, "known_hosts": true, "known_hosts.old": true, "known_hosts2": true,
	"authorized_keys": true, "authorized_keys2": true, "environment": true, "rc": true, "agent": true,
}

// CheckName reports whether name can be a key file in ~/.ssh.
func CheckName(name string) error {
	bad := func(why string) error { return fmt.Errorf("file name %q: %s: %w", name, why, secrets.ErrInvalid) }
	switch {
	case name == "":
		return bad("is empty")
	case len(name) > 128:
		return bad("is too long")
	case name[0] == '.' || name[0] == '-' || strings.HasSuffix(name, "."):
		return bad("must not start with . or - or end with .")
	case reserved[strings.ToLower(name)] || strings.HasSuffix(strings.ToLower(name), ".pub"):
		return bad("is used by ssh for something else")
	}
	for _, c := range name {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.ContainsRune("._-@+", c)) {
			return bad("only letters, digits and . _ - @ +")
		}
	}
	return nil
}

// SSH writes the private key to <dir>/name (0600) and its public half to
// name.pub. Files with other content are kept: the error is fs.ErrExist.
func (t Target) SSH(name, private, public string) (Result, error) {
	if err := CheckName(name); err != nil {
		return Result{}, err
	}
	dir := t.SSHDir
	if dir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return Result{}, err
		}
		dir = filepath.Join(home, ".ssh")
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return Result{}, err
	}
	keyPath := filepath.Join(dir, name)
	key, pub := normal(private), normal(public)
	// Both are checked before either is written.
	haveKey, err := same(keyPath, key)
	if err != nil {
		return Result{}, err
	}
	havePub, err := same(keyPath+".pub", pub)
	if err != nil {
		return Result{}, err
	}
	if haveKey {
		// ssh refuses a private key others can read.
		if err := os.Chmod(keyPath, 0o600); err != nil {
			return Result{}, err
		}
	} else if err := create(keyPath, key, 0o600); err != nil {
		return Result{}, err
	}
	if !havePub {
		if err := create(keyPath+".pub", pub, 0o644); err != nil {
			if !haveKey {
				os.Remove(keyPath)
			}
			return Result{}, err
		}
	}
	return Result{Where: keyPath, Already: haveKey && havePub}, nil
}

// normal ends lines with \n, with one at the end: OpenSSH rejects a
// private key without it.
func normal(s string) []byte {
	return []byte(strings.TrimSpace(strings.ReplaceAll(s, "\r\n", "\n")) + "\n")
}

// same reports whether path holds content; a file with another is an error.
func same(path string, content []byte) (bool, error) {
	st, err := os.Lstat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if st.Mode().IsRegular() && st.Size() <= 1<<20 {
		have, err := os.ReadFile(path)
		if err != nil {
			return false, err
		}
		if bytes.Equal(normal(string(have)), content) {
			return true, nil
		}
	}
	return false, fmt.Errorf("%s is another key, choose another name: %w", path, fs.ErrExist)
}

// create writes a new file; it never follows a link or replaces a file.
func create(path string, content []byte, mode fs.FileMode) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	_, err = f.Write(content)
	if err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		os.Remove(path)
	}
	return err
}

// ErrNoGPG: gpg is not installed.
var ErrNoGPG = errors.New("gpg is not installed (GnuPG)")

// GPG imports an armored private key: the public half goes to gpg's
// keyring, the private one to gpg-agent. The key goes to gpg's stdin, not
// to a file or the command line. A protected key keeps its passphrase,
// gpg-agent asks for it on first use.
func (t Target) GPG(ctx context.Context, private, fingerprint string) (Result, error) {
	gpg, err := exec.LookPath("gpg")
	if err != nil {
		return Result{}, ErrNoGPG
	}
	ctx, cancel := context.WithTimeout(ctx, time.Minute)
	defer cancel()
	run := func(stdin []byte, args ...string) (string, string, error) {
		base := []string{"--batch", "--no-tty"}
		if t.GPGHome != "" {
			base = append(base, "--homedir", t.GPGHome)
		}
		cmd := exec.CommandContext(ctx, gpg, append(base, args...)...)
		cmd.Env = append(os.Environ(), "LC_ALL=C")
		var out, errOut bytes.Buffer
		cmd.Stdin, cmd.Stdout, cmd.Stderr = bytes.NewReader(stdin), &out, &errOut
		// gpg starts gpg-agent, which may hold the pipes open.
		cmd.WaitDelay = 2 * time.Second
		err := cmd.Run()
		if errors.Is(err, exec.ErrWaitDelay) {
			err = nil
		}
		return out.String(), strings.TrimSpace(errOut.String()), err
	}
	st, msg, err := run(normal(private), "--status-fd", "1", "--import")
	changed := false
	for _, line := range strings.Split(st, "\n") {
		var flags int
		var fpr string
		if n, _ := fmt.Sscanf(line, "[GNUPG:] IMPORT_OK %d %s", &flags, &fpr); n == 2 && flags&15 != 0 {
			changed = true // new key, user ids, signatures or subkeys
		}
	}
	if err != nil {
		return Result{}, fmt.Errorf("gpg --import: %w: %s", err, msg)
	}
	// gpg can succeed with the public half only; the secret one must be there.
	list, msg, err := run(nil, "--with-colons", "--list-secret-keys", fingerprint)
	if err != nil || !strings.Contains(list, ":"+fingerprint+":") {
		return Result{}, fmt.Errorf("gpg did not take the private key: %s", msg)
	}
	where := t.GPGHome
	if where == "" {
		where = "gpg-agent"
	}
	return Result{Where: where, Already: !changed}, nil
}
