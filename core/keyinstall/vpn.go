package keyinstall

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/SelfHold/shard/core/crypto"
	"github.com/SelfHold/shard/core/secrets"
)

// ErrNoNM: NetworkManager cannot be used here.
var ErrNoNM = errors.New("NetworkManager (nmcli) is not installed")

var nmUUID = regexp.MustCompile(`\(([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\)`)

// CheckVPNName reports whether name can name a NetworkManager connection.
func CheckVPNName(name string) error {
	bad := func(why string) error { return fmt.Errorf("connection name: %s: %w", why, secrets.ErrInvalid) }
	switch {
	case strings.TrimSpace(name) == "" || name != strings.TrimSpace(name):
		return bad("is empty or has spaces around it")
	case utf8.RuneCountInString(name) > 128 || !utf8.ValidString(name):
		return bad("is too long or not text")
	case name[0] == '-':
		return bad("must not start with -")
	case strings.ContainsFunc(name, unicode.IsControl):
		return bad("has control characters")
	}
	return nil
}

// OpenVPN adds the configuration to NetworkManager as a connection of
// this user that does not start by itself. A connection with the same
// name is kept: the error is fs.ErrExist. Passwords are not handed over,
// NetworkManager asks for them when connecting. Its plugin keeps the
// certificates and keys as 0600 files in the user's home and drops
// directives that run scripts.
func (t Target) OpenVPN(ctx context.Context, name, config, username string) (res Result, err error) {
	if err := CheckVPNName(name); err != nil {
		return Result{}, err
	}
	info, err := secrets.ParseOpenVPN(config)
	if err != nil {
		return Result{}, err
	}
	nmcli := t.NMCLI
	if nmcli == "" {
		nmcli = "nmcli"
	}
	if nmcli, err = exec.LookPath(nmcli); err != nil {
		return Result{}, ErrNoNM
	}
	me, err := user.Current()
	if err != nil {
		return Result{}, err
	}
	ctx, cancel := context.WithTimeout(ctx, time.Minute)
	defer cancel()
	run := func(ctx context.Context, args ...string) (string, error) {
		cmd := exec.CommandContext(ctx, nmcli, args...)
		cmd.Env = append(os.Environ(), "LC_ALL=C")
		cmd.WaitDelay = 2 * time.Second
		var out, errOut bytes.Buffer
		cmd.Stdout, cmd.Stderr = &out, &errOut
		if err := cmd.Run(); err != nil {
			msg := strings.TrimSpace(errOut.String())
			if strings.Contains(msg, "VPN plugin") || strings.Contains(msg, "unknown VPN") {
				msg += " (is the NetworkManager OpenVPN plugin installed?)"
			}
			return "", fmt.Errorf("nmcli: %w: %s", err, msg)
		}
		return out.String(), nil
	}
	list, err := run(ctx, "-t", "-e", "no", "-f", "NAME", "connection", "show")
	if err != nil {
		return Result{}, err
	}
	for _, have := range strings.Split(list, "\n") {
		if have == name {
			return Result{}, fmt.Errorf("NetworkManager already has a connection %q, choose another name: %w", name, fs.ErrExist)
		}
	}

	// nmcli only imports files. The runtime directory is in memory; the
	// random name keeps the plugin from replacing another connection's
	// certificates, which it names after the file.
	dir, err := os.MkdirTemp(os.Getenv("XDG_RUNTIME_DIR"), "shard-vpn-")
	if err != nil {
		return Result{}, err
	}
	defer os.RemoveAll(dir)
	base := "shard-" + crypto.RandomID(8)
	file := filepath.Join(dir, base+".ovpn")
	if err := create(file, normal(config), 0o600); err != nil {
		return Result{}, err
	}
	uuid := ""
	defer func() {
		if err == nil {
			return
		}
		// Nothing half installed, even when the caller has given up.
		undo, cancel := context.WithTimeout(context.WithoutCancel(ctx), 20*time.Second)
		defer cancel()
		if uuid != "" {
			if _, e := run(undo, "connection", "delete", "uuid", uuid); e != nil {
				err = fmt.Errorf("%w; the connection %s was left in NetworkManager", err, base)
				return
			}
		}
		removeCerts(base)
	}()
	out, err := run(ctx, "connection", "import", "type", "openvpn", "file", file)
	if err != nil {
		return Result{}, err
	}
	m := nmUUID.FindStringSubmatch(out)
	if m == nil {
		return Result{}, fmt.Errorf("nmcli did not tell which connection it made (%s)", base)
	}
	uuid = m[1]
	args := []string{"connection", "modify", "uuid", uuid, "connection.id", name,
		"connection.autoconnect", "no", "connection.permissions", "user:" + me.Username}
	// Characters nmcli would read as its own syntax: NetworkManager asks then.
	if info.NeedsLogin && username != "" && !strings.ContainsAny(username, ",=\\\r\n") {
		args = append(args, "+vpn.data", "username="+username)
	}
	if _, err = run(ctx, args...); err != nil {
		return Result{}, err
	}
	return Result{Where: "NetworkManager: " + name}, nil
}

// removeCerts deletes what the plugin extracted from the file base.
func removeCerts(base string) {
	data := os.Getenv("XDG_DATA_HOME")
	if data == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return
		}
		data = filepath.Join(home, ".local", "share")
	}
	files, _ := filepath.Glob(filepath.Join(data, "networkmanagement", "certificates", "nm-openvpn", base+"-*"))
	for _, f := range files {
		os.Remove(f)
	}
}
