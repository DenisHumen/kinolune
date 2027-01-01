// SPDX-License-Identifier: MPL-2.0

package authhelper

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"strings"
	"time"
)

// A ticket proves to the files helper (DIST-049) that a person gave the right
// password here: the web daemon cannot make one. Whoever takes the daemon over
// gets the files of those who are logged in, not of everybody.

// TicketKeyPath is the key of both helpers: root only, new at every boot.
const TicketKeyPath = "/run/kinolune-login/key"

// TicketAge is how long a ticket is good for; the daemon ends sessions sooner.
const TicketAge = 24 * time.Hour

const keySize = 32

// ErrTicket: not ours, or too old.
var ErrTicket = errors.New("log in again")

// TicketKey reads the key, or makes it.
func TicketKey(path string) ([]byte, error) {
	for range 50 {
		b, err := os.ReadFile(path)
		if err == nil && len(b) == keySize {
			return b, nil
		}
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, err
		}
		key := make([]byte, keySize)
		_, _ = rand.Read(key)
		tmp := path + "." + rand.Text()
		if err := os.WriteFile(tmp, key, 0o600); err != nil {
			return nil, err
		}
		err = os.Link(tmp, path) // whoever is first
		_ = os.Remove(tmp)
		if err != nil && !errors.Is(err, fs.ErrExist) {
			return nil, err
		}
	}
	return nil, errors.New("no key for tickets")
}

type ticket struct {
	User string `json:"u"`
	UID  int    `json:"i"`
	Till int64  `json:"t"`
}

func sign(key []byte, body string) string {
	m := hmac.New(sha256.New, key)
	m.Write([]byte("kinolune files ticket 1\x00" + body))
	return base64.RawURLEncoding.EncodeToString(m.Sum(nil))
}

// NewTicket for a person whose password was right just now.
func NewTicket(key []byte, user string, uid int, now time.Time) string {
	b, _ := json.Marshal(ticket{User: user, UID: uid, Till: now.Add(TicketAge).Unix()})
	body := base64.RawURLEncoding.EncodeToString(b)
	return body + "." + sign(key, body)
}

// ReadTicket tells whose it is.
func ReadTicket(key []byte, s string, now time.Time) (user string, uid int, err error) {
	body, mac, ok := strings.Cut(s, ".")
	if !ok || len(key) != keySize || !hmac.Equal([]byte(mac), []byte(sign(key, body))) {
		return "", 0, ErrTicket
	}
	b, err := base64.RawURLEncoding.DecodeString(body)
	var t ticket
	if err != nil || json.Unmarshal(b, &t) != nil || now.Unix() > t.Till || !ValidUserName(t.User) || t.UID < DefaultPolicy.MinUID {
		return "", 0, ErrTicket
	}
	return t.User, t.UID, nil
}
