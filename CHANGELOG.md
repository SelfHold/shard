# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Before 1.0.0 the on-storage format and the gRPC API may change between minor versions.

## [Unreleased]

## [0.6.1] - 2026-12-25

### Changed

- **Passwords on desktop: the groups and the list scroll separately.** The title, tabs and
  banners stay in place; a long list no longer scrolls the groups out of view. Of the list only
  the rows scroll: the search, column headers and page controls stay in view. Of the groups,
  too: the title and the "New group" button stay in view.

## [0.6.0] - 2026-12-22

### Added

- **Accounts: a password with its 2FA, linked to a server.** "Merge" joins a password with
  another password or with a 2FA entry into one account, asking which value to keep for every
  field the two fill differently (title, login, password, URL, notes, group, 2FA, server); the
  other entry is removed on all devices. Merging a password with a server links it to the
  server instead. A password shows its live 2FA code in the list (and is listed among the 2FA
  codes), the editor can add, change or remove its 2FA and server, and a server row expands to
  the passwords of the services on it. Edit accounts only on devices with this version: an
  older one drops the 2FA and the server link when it saves the entry.

### Changed

- **Header buttons in fixed groups**: the transfers pill, the screens, Vault and Lock, and the
  window buttons, with a separator between the groups (the one after the pill only while it
  shows).

### Fixed

- **Status bar**: the device, the mount point and the version sit at the right edge, as in
  Cellar, instead of in the middle of the bar.

## [0.5.0] - 2026-12-08

### Added

- **macOS app.** `make build-mac` builds `Shard.app` (arm64 and Intel) with `shardd` inside;
  `make package-mac` makes a disk image, and releases carry it. The mount needs macFUSE.
- **Transfer queue.** Uploads and downloads (opening a file on the phone, "Save as",
  uploading files and folders) show in a pill at the top of the window: how many run and how
  far they got, or that they are done or failed. A tap opens the list with progress, sizes,
  errors and a cancel button for each running transfer; the background download of files kept
  on the device is listed there too. The core keeps the last 20 finished transfers until
  "Clear finished".
- **Android: "Save as…" for files.** The system picker asks where to put the file (Downloads,
  an SD card, another app's storage); the file is downloaded and copied there.

### Changed

- **Dropdowns and window buttons match the other SelfHold apps.** A select's list opens under
  its field and flips above it or slides sideways to stay inside the window; long badge text ends
  with "…" instead of breaking the row; the window buttons light up as softly as the nav links.

### Fixed

- **Less CPU while idle.** The green status dot no longer pulses: it made the app redraw the
  whole window on every frame for as long as it was on screen, which cost about half a CPU core
  and made the app sluggish. Only the red error dot still pulses.
- **Window content in a quarter of the window** after closing or opening the laptop lid while
  the app was minimized. The window now gets its right size when it is restored.
- **Copies of opened files no longer pile up.** Opening a file downloads a copy into the app's
  cache; it is now removed when the next file is opened and when the app starts.

## [0.4.1] - 2026-12-02

### Fixed

- **Linux: the window after a monitor change.** When the monitor configuration changed
  (a monitor plugged in or out, the lid closed, another resolution or scale), the window
  became huge and cut off (X11) or drew into a quarter of itself (Wayland). The window now
  follows the new scale; it may blink once while it does.

## [0.4.0] - 2026-12-02

### Added

- **RDP servers**: a server entry has a protocol, SSH or RDP. An RDP server logs in with a
  password and keeps its trusted TLS certificates (`x509 SHA256:…`) where an SSH server
  keeps host keys. Connector API: `Server.protocol`; apps that speak only SSH skip the
  others. Update every device: an older version shows an RDP server as SSH and refuses to
  save it.

## [0.3.0] - 2026-11-30

### Added

- **GPG keys** in the password safe; the fingerprint, user id and public key are computed
  from the private key. Update every device: older versions do not know this kind of entry.
- **Install locally** for SSH and GPG keys (desktop): an SSH key is written to `~/.ssh`
  without replacing existing files, a GPG key is imported into gpg and gpg-agent.
- **VPN** tab in the password safe: OpenVPN configurations (`.ovpn` with certificates and keys
  inside), with the login. On Linux **Install locally** adds one to NetworkManager (needs its
  OpenVPN plugin); anywhere it can be saved back to a file. Update every device: older versions
  do not know this kind of entry and lose the configuration if they edit it.
- The VPN tab also takes **Amnezia** configurations: AmneziaWG and WireGuard `.conf` files and
  `vpn://` keys of AmneziaVPN (also as bare base64), including paid ones. On Linux Install
  locally puts AmneziaWG into `/etc/amnezia/amneziawg` for `awg-quick`, also out of a key of
  one's own server. A subscription key holds no tunnel: it is copied into AmneziaVPN.
- **Bulk changes** in the password safe: tick entries (or all that the filters show) and move
  them to a group or delete them, in one commit.
- **Key generation** in the password safe: SSH and GPG keys (Ed25519 or RSA 4096, optionally
  encrypted with a passphrase) and web3 keys (EVM, Solana). The core makes the private key
  and stores it sealed.

### Changed

- The password safe has five tabs: Passwords, Keys (SSH, GPG, web3), Servers, VPN, 2FA codes.

### Fixed

- A change (also a login saved by a connected app) no longer waits while packed journal
  segments are removed from a slow storage. It could appear minutes late.

## [0.2.0] - 2026-11-29

### Changed

- The project is now called **Shard** and lives at <https://github.com/SelfHold/shard>.
  Every identifier follows the new name (clean break, nothing is migrated): Go module
  `github.com/SelfHold/shard`, CLI `shard` and daemon `shardd`, vault file `vault.shard`,
  config dir `<config dir>/selfhold/shard`, mount `~/Shard`, sockets `selfhold-shard*.sock`,
  Android package `dev.selfhold.shard`, proto packages `selfhold.shard.v1` and
  `selfhold.shard.connector.v1`, AIDL `dev.selfhold.shard.connector.IShardConnector`
  (bind action `dev.selfhold.shard.connector.BIND`), env vars `SHARD_*`. Key derivation
  labels changed too, so data written by earlier builds cannot be read.
- Android notifications and the file picker root follow the language chosen in the
  app (English by default) instead of the system locale.
- Documentation for the public repository: English README with a Russian translation,
  `docs/ARCHITECTURE.md` with the invariants, updated CONTRIBUTING and SECURITY.
  Windows is no longer documented as a platform (its builds are not maintained).

### Added

- **Login labels** (Connector API v1, § 12.5): apps put labels on logins (`Login.labels`,
  e.g. Enclave's browser profile) and name them in their record `shard.labels`. The
  password list shows them, filters by them, and the editor moves a login to another
  label or gives one to a login made in Shard.
- **Connected apps** (Connector API v1, `proto/connector.proto`, `docs/CONNECTOR.md`):
  other apps keep small records (settings files) in the vault, the same on all devices.
  Pairing per device with a 6-digit code (app UI dialog, Vault → Connected apps,
  `shard apps`), compare-and-swap writes, concurrent offline writes kept as versions for
  the app to merge, a per-app key (`AppKey`), `Watch`. Served by `shardd` on its own
  socket (`connector.json`) and on Android by the bound service `ConnectorService`
  (AIDL). New journal operation `app`; older devices carry it without reading it.
- **Password store in the Connector API** (`docs/CONNECTOR.md` § 12): a pairing scope
  `passwords` (asked in `PairingRequest.scopes`, shown plainly in the pairing dialog and
  the Android notification, grantable as "records only" or "all", revocable without
  unpairing → `Change{SCOPES}`). With it an app (the Enclave browser) lists, reads and
  writes the website logins of the safe (`ListLogins`, `GetLogins`, `PutLogin` /
  `DeleteLogin` with compare-and-swap, `ListChanges` with a per-device cursor,
  `Change{LOGIN}`); `TouchLogin` keeps use counters on the device only. Browser fields
  (form fields, `extra` ≤ 16 KiB) stay when the entry is edited in Shard; "never
  save" sites are a hidden entry kind. Vault → Connected apps shows which apps have the
  scope and when they last read passwords. `shard apps approve ID passwords`, `shard apps scopes`.
- **SSH keys and servers in the Connector API** (`docs/CONNECTOR.md` § 13–14), for
  Postern and Cellar. Scope `ssh_keys`: `ListSshKeys` (no secrets) and
  `GetSshKeys` (private key + passphrase, logged as a secret read), `Change{SSH_KEY}`;
  read only. Scope `servers`: one server list shared by every app (`ListServers`,
  `GetServers`, `PutServer` / `DeleteServer` with compare-and-swap, `ListServerChanges`
  with its own per-device cursor, `Change{SERVER}`; ≤ 10 000 servers, `extra` ≤ 16 KiB
  kept for the apps). Servers are a new safe entry kind (`SECRET_SERVER`): the app
  lists, shows and edits them (host, user, login method, SSH key, jump server, folder,
  tags, trusted host keys), and an SSH key's card lists the servers that use it. The
  pairing dialog, the Android notification and `shard apps` name each scope; Vault →
  Connected apps shows when each app last read passwords, keys and server passwords,
  and takes each scope away on its own.

## [0.1.0] - 2026-11-13

First version (not published as a release).

### Added

- **Core (Go).**
  - Password-protected vault (`vault.shard`, Argon2id) with the master key, k/m, storages
    and devices; a copy is kept in every storage and merged across devices.
  - Storages on top of rclone (Google Drive, Mega, S3, WebDAV, Dropbox, OneDrive,
    Yandex Disk, local folders and more), identified by ID: several accounts of one
    type are independent storages; failure domains guide shard placement.
  - Keyed FastCDC chunking with packing of small files, XChaCha20-Poly1305 encryption,
    HMAC object names and Reed-Solomon k+m erasure coding (one shard per storage).
  - Serverless index: per-device encrypted operation journals folded deterministically
    by Lamport clock; concurrent edits produce conflict copies. Journals are packed by
    their owner every 64 segments.
  - Quorum lease locks for files open for writing, with expiry and a 30 s hold after close.
  - Files on demand with a local cache, pins and "keep everything on device";
    sequential-read prefetch, reads from the fastest storages and hedged shard requests.
  - Maintenance: `repair` (scrub with checksums, rewrite missing shards, move data off
    disabled storages, re-encode after a k/m change, optional rebalance) and `gc` with
    a 7-day grace period.
  - Password safe: passwords, SSH keys, web3 keys (Ethereum/EVM, Solana) and TOTP 2FA
    records with recovery codes, in groups with a picture; metadata and secrets are
    sealed with separate keys. Public keys, fingerprints and addresses are derived by
    the core.
- **CLI `shard`:** `init`, `passwd`, `backend add|ls|enable|disable`, `status`, `ls`,
  `put`, `get`, `cat`, `mkdir`, `rm`, `mv`, `pin`, `unpin`, `pins`, `lock`, `sync`,
  `repair`, `redundancy`, `gc`.
- **Daemon `shardd`:** gRPC API for the app, vault mount (FUSE on Linux, WinFsp on
  Windows), background sync and an on-disk upload queue that survives restarts.
- **App (Flutter) for Linux, Windows and Android:** unlock and first setup, files,
  storages (add wizard with browser sign-in for Drive, OneDrive, Dropbox), maintenance,
  vault settings, password safe with 2FA codes, event log; English and Russian UI;
  desktop tray; fingerprint unlock on Android.
- **Android:** in-process core (gomobile AAR), foreground sync service and a
  DocumentsProvider that exposes the vault in the system file picker with streamed reads.

[Unreleased]: https://github.com/SelfHold/shard/compare/v0.6.1...HEAD
[0.6.1]: https://github.com/SelfHold/shard/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/SelfHold/shard/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/SelfHold/shard/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/SelfHold/shard/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/SelfHold/shard/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/SelfHold/shard/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/SelfHold/shard/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/SelfHold/shard/releases/tag/v0.1.0
