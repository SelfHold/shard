package secrets

import (
	"bytes"
	"crypto"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/rsa"
	"encoding/hex"
	"encoding/pem"
	"strings"
	"unicode"

	"github.com/ProtonMail/go-crypto/openpgp"
	"github.com/ProtonMail/go-crypto/openpgp/armor"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
	"github.com/decred/dcrd/dcrec/secp256k1/v4"
	"golang.org/x/crypto/ssh"
)

// Algorithm of a generated SSH or GPG key.
type Algorithm string

const (
	AlgEd25519 Algorithm = "ed25519"
	AlgRSA4096 Algorithm = "rsa4096"
)

const rsaBits = 4096

// KeySpec is what a key is generated from. The kind and the network (web3),
// the comment (SSH) and the passphrase come from the entry itself.
type KeySpec struct {
	Algorithm   Algorithm // SSH and GPG
	Name, Email string    // GPG user id
}

// Generate makes a new private key for an SSH, GPG or web3 entry and puts
// it into d. With d.Passphrase an SSH or GPG key is encrypted with it.
func Generate(m Meta, d *Data, s KeySpec) error {
	if d.PrivateKey != "" {
		return invalid("give a private key or generate one, not both")
	}
	var err error
	switch m.Kind {
	case KindSSH:
		d.PrivateKey, err = generateSSH(s.Algorithm, d.Passphrase, m.Comment)
	case KindGPG:
		d.PrivateKey, err = generateGPG(s, d.Passphrase)
	case KindWeb3:
		d.PrivateKey, err = generateWeb3(m.Network)
	default:
		return invalid("only SSH, GPG and web3 keys are generated")
	}
	return err
}

func generateSSH(a Algorithm, passphrase, comment string) (string, error) {
	var key crypto.PrivateKey
	var err error
	switch a {
	case AlgEd25519:
		_, key, err = ed25519.GenerateKey(rand.Reader)
	case AlgRSA4096:
		key, err = rsa.GenerateKey(rand.Reader, rsaBits)
	default:
		return "", invalidf("unknown algorithm %q", a)
	}
	if err != nil {
		return "", err
	}
	comment = strings.ReplaceAll(strings.TrimSpace(comment), "\n", " ")
	var block *pem.Block
	if passphrase != "" {
		block, err = ssh.MarshalPrivateKeyWithPassphrase(key, comment, []byte(passphrase))
	} else {
		block, err = ssh.MarshalPrivateKey(key, comment)
	}
	if err != nil {
		return "", err
	}
	return string(pem.EncodeToMemory(block)), nil
}

// generateGPG makes a v4 key (gpg reads no v6 keys) that certifies and
// signs, with an encryption subkey. It does not expire.
func generateGPG(s KeySpec, passphrase string) (string, error) {
	name, email := strings.TrimSpace(s.Name), strings.TrimSpace(s.Email)
	if name == "" && email == "" {
		return "", invalid("a GPG key needs a name or an email")
	}
	for _, v := range []string{name, email} {
		if len(v) > maxTitle || strings.ContainsAny(v, "()<>") || strings.ContainsFunc(v, unicode.IsControl) {
			return "", invalid("the name or email is too long or has characters a user id cannot hold: ( ) < >")
		}
	}
	cfg := &packet.Config{DefaultHash: crypto.SHA256, DefaultCipher: packet.CipherAES256}
	switch s.Algorithm {
	case AlgEd25519:
		cfg.Algorithm, cfg.Curve = packet.PubKeyAlgoEdDSA, packet.Curve25519
	case AlgRSA4096:
		cfg.Algorithm, cfg.RSABits = packet.PubKeyAlgoRSA, rsaBits
	default:
		return "", invalidf("unknown algorithm %q", s.Algorithm)
	}
	e, err := openpgp.NewEntity(name, "", email, cfg)
	if err != nil {
		return "", err
	}
	if passphrase != "" {
		if err := e.EncryptPrivateKeys([]byte(passphrase), cfg); err != nil {
			return "", err
		}
	}
	var buf bytes.Buffer
	w, err := armor.Encode(&buf, "PGP PRIVATE KEY BLOCK", nil)
	if err != nil {
		return "", err
	}
	// NewEntity signed everything; an encrypted key cannot sign again.
	if err := e.SerializePrivateWithoutSigning(w, cfg); err != nil {
		return "", err
	}
	if err := w.Close(); err != nil {
		return "", err
	}
	return buf.String() + "\n", nil
}

// generateWeb3 returns the form wallets import: 0x and hex digits for EVM,
// the base58 keypair for Solana.
func generateWeb3(n Network) (string, error) {
	switch n {
	case NetworkEVM, "":
		k, err := secp256k1.GeneratePrivateKey()
		if err != nil {
			return "", err
		}
		defer k.Zero()
		b := k.Serialize()
		defer wipe(b)
		return "0x" + hex.EncodeToString(b), nil
	case NetworkSolana:
		_, k, err := ed25519.GenerateKey(rand.Reader)
		if err != nil {
			return "", err
		}
		defer wipe(k)
		return base58Encode(k), nil
	}
	return "", invalidf("unknown network %q", n)
}
