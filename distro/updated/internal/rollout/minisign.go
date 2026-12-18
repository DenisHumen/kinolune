// SPDX-License-Identifier: MPL-2.0

package rollout

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
)

// PublicKey is a minisign public key.
type PublicKey struct {
	ID  [8]byte
	Key ed25519.PublicKey
}

// ParsePublicKey reads a minisign public key: the file (an untrusted
// comment line, then the key) or the base64 line alone.
func ParsePublicKey(text string) (PublicKey, error) {
	var line string
	for _, l := range strings.Split(strings.TrimSpace(text), "\n") {
		l = strings.TrimSpace(l)
		if l != "" && !strings.HasPrefix(l, "untrusted comment:") {
			line = l
			break
		}
	}
	raw, err := base64.StdEncoding.DecodeString(line)
	if err != nil || len(raw) != 42 || string(raw[:2]) != "Ed" {
		return PublicKey{}, errors.New("not a minisign public key")
	}
	var k PublicKey
	copy(k.ID[:], raw[2:10])
	k.Key = ed25519.PublicKey(bytes.Clone(raw[10:]))
	return k, nil
}

// ErrBadSignature: the signature does not verify with any trusted key.
var ErrBadSignature = errors.New("minisign signature does not verify")

// Verify checks the minisign signature file sig of msg against keys: the
// signature of the file ("ED": of its BLAKE2b-512 hash, the default; "Ed":
// of the file itself) and the global signature over the trusted comment.
// Returns the trusted comment.
func Verify(msg, sig []byte, keys []PublicKey) (string, error) {
	lines := strings.Split(strings.ReplaceAll(string(sig), "\r\n", "\n"), "\n")
	if len(lines) < 4 || !strings.HasPrefix(lines[0], "untrusted comment:") ||
		!strings.HasPrefix(lines[2], "trusted comment: ") {
		return "", errors.New("not a minisign signature")
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(lines[1]))
	if err != nil || len(raw) != 74 {
		return "", errors.New("not a minisign signature")
	}
	alg, id, s := string(raw[:2]), raw[2:10], raw[10:]
	trusted := strings.TrimPrefix(lines[2], "trusted comment: ")
	global, err := base64.StdEncoding.DecodeString(strings.TrimSpace(lines[3]))
	if err != nil || len(global) != ed25519.SignatureSize {
		return "", errors.New("not a minisign signature")
	}
	signed := msg
	switch alg {
	case "ED":
		h := blake2b512(msg)
		signed = h[:]
	case "Ed":
	default:
		return "", fmt.Errorf("minisign algorithm %q is not supported", alg)
	}
	for _, k := range keys {
		if !bytes.Equal(k.ID[:], id) {
			continue
		}
		if !ed25519.Verify(k.Key, signed, s) {
			return "", ErrBadSignature
		}
		if !ed25519.Verify(k.Key, append(bytes.Clone(s), trusted...), global) {
			return "", fmt.Errorf("%w (trusted comment)", ErrBadSignature)
		}
		return trusted, nil
	}
	return "", fmt.Errorf("%w: signed by an unknown key", ErrBadSignature)
}
