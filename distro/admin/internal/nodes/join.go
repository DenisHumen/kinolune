// SPDX-License-Identifier: MPL-2.0

package nodes

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"
)

// Joining: server A asks, server B is asked.
//
//  1. A sends a commitment to its random number, B answers with its own.
//  2. A opens its number. Both make the same six digits out of the two
//     numbers and the two certificates.
//  3. A person compares the digits and agrees on A and on B.
//
// A computer in the middle shows its own certificate to both, so the digits
// differ. It cannot search for a number that makes them equal: each side is
// bound before it sees the number of the other. It has one try in a million
// for every code a person looks at.

// JoinTTL is how long a request waits for the person.
const JoinTTL = 5 * time.Minute

// Errors of joining.
var (
	ErrNotKinolune = errors.New("no Kinolune OS with several servers at this address")
	ErrBusy        = errors.New("another server is being added")
	ErrTaken       = errors.New("this server is already in a datacenter")
	ErrSelf        = errors.New("this is the same server")
	ErrMember      = errors.New("this server is already here")
	ErrGone        = errors.New("the request is over")
	ErrCheat       = errors.New("the numbers do not match")
)

// Side of a request on this server.
type Side string

const (
	// Asks: the adding began here.
	Asks Side = "asks"
	// Asked: another server wants to take this one in.
	Asked Side = "asked"
)

// Join is a request between this server and another one.
type Join struct {
	Side        Side
	Peer        Member // what it says about itself, and the certificate it showed
	Code        string // "" until both numbers are known
	Here, There bool   // agreed on this server, on the other
	Until       time.Time

	commit []byte
	mine   []byte
	theirs []byte
}

// Joins holds the one request of the moment.
type Joins struct {
	mu  sync.Mutex
	cur *Join
}

func random() []byte {
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	return b
}

func commitment(number []byte, from, to string) []byte {
	h := sha256.New()
	for _, p := range [][]byte{[]byte("kinolune-node-commit-1"), number, []byte(from), []byte(to)} {
		_ = binary.Write(h, binary.BigEndian, uint32(len(p)))
		h.Write(p)
	}
	return h.Sum(nil)
}

// code is what people compare: from, a are of the server that asks.
func code(from, to string, a, b []byte) string {
	h := sha256.New()
	for _, p := range [][]byte{[]byte("kinolune-node-code-1"), []byte(from), []byte(to), a, b} {
		_ = binary.Write(h, binary.BigEndian, uint32(len(p)))
		h.Write(p)
	}
	return fmt.Sprintf("%06d", binary.BigEndian.Uint64(h.Sum(nil)[:8])%1_000_000)
}

// Current is the request that waits now.
func (j *Joins) Current(now time.Time) (Join, bool) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if !j.aliveLocked(now) {
		return Join{}, false
	}
	return *j.cur, true
}

func (j *Joins) aliveLocked(now time.Time) bool {
	if j.cur != nil && !now.Before(j.cur.Until) {
		j.cur = nil
	}
	return j.cur != nil
}

// Drop ends the request with peer (any, when "").
func (j *Joins) Drop(peer string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.cur != nil && (peer == "" || j.cur.Peer.Fingerprint == peer) {
		j.cur = nil
	}
}

// begin: on A. It returns the commitment for B.
func (j *Joins) begin(me string, peer Member, now time.Time) (string, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.aliveLocked(now) {
		return "", ErrBusy
	}
	n := random()
	j.cur = &Join{Side: Asks, Peer: peer, Until: now.Add(JoinTTL), mine: n}
	return hex.EncodeToString(commitment(n, me, peer.Fingerprint)), nil
}

// asked: on B, the commitment of A came. It returns the number of B.
func (j *Joins) asked(peer Member, commit string, now time.Time) (string, error) {
	c, err := hex.DecodeString(commit)
	if err != nil || len(c) != sha256.Size {
		return "", ErrCheat
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	// A second request never replaces the first: a stranger could swap the
	// code under the eyes of the person.
	if j.aliveLocked(now) {
		return "", ErrBusy
	}
	n := random()
	j.cur = &Join{Side: Asked, Peer: peer, Until: now.Add(JoinTTL), mine: n, commit: c}
	return hex.EncodeToString(n), nil
}

// answered: on A, the number of B came. It returns the number of A.
func (j *Joins) answered(me, peer, number string, now time.Time) (string, error) {
	n, err := hex.DecodeString(number)
	if err != nil || len(n) != 32 {
		return "", ErrCheat
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	if !j.aliveLocked(now) || j.cur.Side != Asks || j.cur.Peer.Fingerprint != peer || j.cur.theirs != nil {
		return "", ErrGone
	}
	j.cur.theirs = n
	j.cur.Code = code(me, peer, j.cur.mine, n)
	return hex.EncodeToString(j.cur.mine), nil
}

// opened: on B, the number of A came and must be the promised one.
func (j *Joins) opened(me, peer, number string, now time.Time) error {
	n, err := hex.DecodeString(number)
	if err != nil || len(n) != 32 {
		return ErrCheat
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	if !j.aliveLocked(now) || j.cur.Side != Asked || j.cur.Peer.Fingerprint != peer || j.cur.theirs != nil {
		return ErrGone
	}
	if subtle.ConstantTimeCompare(commitment(n, peer, me), j.cur.commit) != 1 {
		j.cur = nil
		return ErrCheat
	}
	j.cur.theirs = n
	j.cur.Code = code(peer, me, n, j.cur.mine)
	return nil
}

// Agree: the person here saw shown and says it is the same on the other.
func (j *Joins) Agree(shown string, now time.Time) (Join, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if !j.aliveLocked(now) || j.cur.Code == "" || strings.TrimSpace(shown) != j.cur.Code {
		return Join{}, ErrGone
	}
	j.cur.Here = true
	return *j.cur, nil
}

// agreedThere: the other server says its person agreed.
func (j *Joins) agreedThere(peer string, now time.Time) (Join, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if !j.aliveLocked(now) || j.cur.Code == "" || j.cur.Peer.Fingerprint != peer {
		return Join{}, ErrGone
	}
	j.cur.There = true
	return *j.cur, nil
}
