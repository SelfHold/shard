package keyinstall

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os/exec"
	"regexp"
	"strings"
	"time"

	"github.com/SelfHold/shard/core/secrets"
)

// ErrNotHere: something the installation needs is missing on this
// computer, or the user did not allow it.
var ErrNotHere = errors.New("cannot be installed here")

// awgDir is where awg-quick looks for configurations.
const awgDir = "/etc/amnezia/amneziawg"

// The rule of awg-quick (and of Linux for interface names), without names
// that are options or hidden files.
var awgName = regexp.MustCompile(`^[a-zA-Z0-9_=+][a-zA-Z0-9_=+.-]{0,14}$`)

// Run as root with fixed text: the directory and the name are arguments,
// the configuration is stdin. Never replaces a file.
const awgScript = `set -Cu; umask 077; f="$1/$2.conf"
mkdir -p -- "$1" || exit 1
if [ -e "$f" ] || [ -L "$f" ]; then exit 17; fi
cat > "$f" || { rm -f -- "$f"; exit 1; }`

// VPN installs a configuration or AmneziaVPN key of the safe: OpenVPN into
// NetworkManager, AmneziaWG for awg-quick.
func (t Target) VPN(ctx context.Context, name, config, username string) (Result, error) {
	v, err := secrets.ParseVPN(config)
	if err != nil {
		return Result{}, err
	}
	switch v.NativeType {
	case secrets.VPNOpenVPN:
		return t.OpenVPN(ctx, name, v.Native, username)
	case secrets.VPNAmneziaWG:
		return t.amneziaWG(ctx, name, v.Native)
	}
	if v.Type == secrets.VPNKeyAPI {
		return Result{}, fmt.Errorf("a subscription key holds no tunnel, add it in AmneziaVPN: %w", secrets.ErrInvalid)
	}
	return Result{}, fmt.Errorf("this VPN cannot be installed from here: %w", secrets.ErrInvalid)
}

// amneziaWG writes <name>.conf for awg-quick, as root: pkexec asks the
// user. A configuration with commands is refused, awg-quick would run
// them as root.
func (t Target) amneziaWG(ctx context.Context, name, config string) (Result, error) {
	if !awgName.MatchString(name) {
		return Result{}, fmt.Errorf("interface name %q: 1–15 letters, digits and _ = + . -: %w", name, secrets.ErrInvalid)
	}
	if h := secrets.WireGuardHooks(config); len(h) > 0 {
		return Result{}, fmt.Errorf("the configuration runs commands as root or rewrites itself (%s); remove these lines to install it: %w",
			strings.Join(h, ", "), secrets.ErrInvalid)
	}
	find := func(set, def string) (string, error) {
		if set == "" {
			set = def
		}
		p, err := exec.LookPath(set)
		if err != nil {
			return "", fmt.Errorf("%s is not installed: %w", def, ErrNotHere)
		}
		return p, nil
	}
	if _, err := find(t.AWGQuick, "awg-quick"); err != nil {
		return Result{}, err
	}
	pkexec, err := find(t.Pkexec, "pkexec")
	if err != nil {
		return Result{}, err
	}
	dir := t.AWGDir
	if dir == "" {
		dir = awgDir
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute) // a password is typed
	defer cancel()
	cmd := exec.CommandContext(ctx, pkexec, "/bin/sh", "-c", awgScript, "sh", dir, name)
	cmd.Stdin = bytes.NewReader(normal(config))
	cmd.WaitDelay = 2 * time.Second
	var errOut bytes.Buffer
	cmd.Stderr = &errOut
	if err := cmd.Run(); err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			switch exit.ExitCode() {
			case 17:
				return Result{}, fmt.Errorf("%s/%s.conf is there already, choose another name: %w", dir, name, fs.ErrExist)
			case 126, 127:
				return Result{}, fmt.Errorf("administrator rights were not given: %w", ErrNotHere)
			}
		}
		return Result{}, fmt.Errorf("pkexec: %w: %s", err, strings.TrimSpace(errOut.String()))
	}
	return Result{Where: fmt.Sprintf("%s/%s.conf (sudo awg-quick up %s)", dir, name, name)}, nil
}
