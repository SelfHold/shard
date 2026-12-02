package secrets

import (
	"bytes"
	"encoding/hex"
	"sort"
	"strconv"
	"strings"

	"github.com/ProtonMail/go-crypto/openpgp"
	"github.com/ProtonMail/go-crypto/openpgp/armor"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
)

// GPGKey is the public half of an OpenPGP private key.
type GPGKey struct {
	Type        string // ed25519, rsa4096, ...
	PublicKey   string // armored public key block
	Fingerprint string // upper-case hex, of the primary key
	UserID      string // primary user id: "Name <email>"
}

// GPGPublic derives the public key from an armored private key
// (gpg --armor --export-secret-keys). Exactly one key is accepted, so what
// is installed later is only what was shown. The passphrase is optional:
// the public half is in the clear; when given it must open the key.
func GPGPublic(private, passphrase string) (GPGKey, error) {
	s := strings.TrimSpace(private)
	if s == "" {
		return GPGKey{}, invalid("the private key is empty")
	}
	if strings.Count(s, "-----BEGIN ") != 1 || !strings.Contains(s, "-----BEGIN PGP PRIVATE KEY BLOCK-----") {
		return GPGKey{}, invalid("paste one block of gpg --armor --export-secret-keys")
	}
	list, err := openpgp.ReadArmoredKeyRing(strings.NewReader(s + "\n"))
	if err != nil {
		return GPGKey{}, invalidf("not a GPG private key: %w", err)
	}
	if len(list) != 1 {
		return GPGKey{}, invalidf("%d keys in the block, paste one", len(list))
	}
	e := list[0]
	if e.PrivateKey == nil {
		return GPGKey{}, invalid("there is no private key in the block")
	}
	if passphrase != "" {
		privs := []*packet.PrivateKey{e.PrivateKey}
		for _, sub := range e.Subkeys {
			privs = append(privs, sub.PrivateKey)
		}
		for _, p := range privs {
			// A dummy is a primary key kept offline: nothing to open.
			if p == nil || p.Dummy() || !p.Encrypted {
				continue
			}
			if err := p.Decrypt([]byte(passphrase)); err != nil {
				return GPGKey{}, invalidf("wrong passphrase or damaged key: %w", err)
			}
		}
	}
	var buf bytes.Buffer
	w, err := armor.Encode(&buf, "PGP PUBLIC KEY BLOCK", nil)
	if err == nil {
		err = e.Serialize(w)
	}
	if err == nil {
		err = w.Close()
	}
	if err != nil {
		return GPGKey{}, invalidf("unsupported GPG key: %w", err)
	}
	return GPGKey{
		Type:        gpgType(e.PrimaryKey),
		PublicKey:   buf.String() + "\n",
		Fingerprint: strings.ToUpper(hex.EncodeToString(e.PrimaryKey.Fingerprint)),
		UserID:      gpgUserID(e),
	}, nil
}

func gpgUserID(e *openpgp.Entity) string {
	if id := e.PrimaryIdentity(); id != nil {
		return id.Name
	}
	var names []string
	for n := range e.Identities {
		names = append(names, n)
	}
	sort.Strings(names)
	if len(names) == 0 {
		return ""
	}
	return names[0]
}

// gpgType names the algorithm the way gpg lists it.
func gpgType(k *packet.PublicKey) string {
	bits, _ := k.BitLength()
	switch k.PubKeyAlgo {
	case packet.PubKeyAlgoRSA, packet.PubKeyAlgoRSAEncryptOnly, packet.PubKeyAlgoRSASignOnly:
		return "rsa" + strconv.Itoa(int(bits))
	case packet.PubKeyAlgoDSA:
		return "dsa" + strconv.Itoa(int(bits))
	case packet.PubKeyAlgoECDSA:
		return "ecdsa"
	case packet.PubKeyAlgoEdDSA, packet.PubKeyAlgoEd25519:
		return "ed25519"
	case packet.PubKeyAlgoEd448:
		return "ed448"
	}
	return "openpgp-" + strconv.Itoa(int(k.PubKeyAlgo))
}
