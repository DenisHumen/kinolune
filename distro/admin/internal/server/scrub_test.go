// SPDX-License-Identifier: MPL-2.0

package server

import "testing"

// Names nobody knows: of a refused login (found in QEMU), where a password
// stands too when it was typed in the wrong field.
func TestScrubLoginsOfStrangers(t *testing.T) {
	for in, want := range map[string]string{
		`level=WARN msg="login refused: not an administrator" user=boris addr=x`:     `level=WARN msg="login refused: not an administrator" user=[name] addr=x`,
		`msg="login failed" user="my secret 1" lockout=0s`:                           `msg="login failed" user=[name] lockout=0s`,
		`pam_unix(alpha:auth): authentication failure; ruser= rhost= user=boris`:     `pam_unix(alpha:auth): authentication failure; ruser= rhost= user=[name]`,
		`Invalid user boris from somewhere port 22`:                                  `Invalid user [name] from somewhere port 22`,
		`Failed password for invalid user boris from somewhere`:                      `Failed password for invalid user [name] from somewhere`,
		`pam_unix(sshd:session): session opened for user boris(uid=1001) by (uid=0)`: `pam_unix(sshd:session): session opened for user [name](uid=1001) by (uid=0)`,
		`Failed to start user service: no memory`:                                    `Failed to start user service: no memory`,
	} {
		if got := scrub(in, nil); got != want {
			t.Errorf("%s\n got %s\nwant %s", in, got, want)
		}
	}
}
