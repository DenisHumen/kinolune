// SPDX-License-Identifier: MPL-2.0

package authhelper

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestTicket(t *testing.T) {
	p := filepath.Join(t.TempDir(), "key")
	key, err := TicketKey(p)
	if err != nil {
		t.Fatal(err)
	}
	if again, err := TicketKey(p); err != nil || string(again) != string(key) {
		t.Fatal("another key", err)
	}
	if fi, _ := os.Stat(p); fi.Mode().Perm() != 0o600 {
		t.Error(fi.Mode())
	}
	now := time.Now()
	s := NewTicket(key, "anna", 1000, now)
	if u, uid, err := ReadTicket(key, s, now.Add(time.Hour)); u != "anna" || uid != 1000 || err != nil {
		t.Error(u, uid, err)
	}
	other := NewTicket(make([]byte, keySize), "ben", 1001, now)
	body, _, _ := strings.Cut(other, ".")
	_, mac, _ := strings.Cut(s, ".")
	for what, bad := range map[string]string{"empty": "", "another key": other, "another body": body + "." + mac, "cut": s[:len(s)-1],
		"root": NewTicket(key, "root", 0, now), "old": NewTicket(key, "anna", 1000, now.Add(-TicketAge-time.Hour)), "no key": "."} {
		if _, _, err := ReadTicket(key, bad, now); err == nil {
			t.Error(what)
		}
	}
	if _, _, err := ReadTicket(nil, "."+sign(nil, ""), now); err == nil {
		t.Error("without a key")
	}
}
