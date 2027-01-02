// SPDX-License-Identifier: MPL-2.0

package agent

import "testing"

// What bootc and the registry client say when a person can do something.
func TestKnownCause(t *testing.T) {
	for message, want := range map[string]string{
		"get digest: Get \"https://ghcr.io/v2/\": dial tcp: lookup ghcr.io on 192.168.1.1:53: no such host": CodeOffline,
		"Get \"https://ghcr.io/v2/\": net/http: TLS handshake timeout":                                      CodeOffline,
		"error: Upgrading: Staging: Importing: No space left on device (os error 28)":                       CodeNoSpace,
		"Source image rejected: A signature was required, but no signature exists":                          CodeSignature,
		"error: Upgrading: something new":                                                                   "",
	} {
		if got := knownCause(message); got != want {
			t.Errorf("%s: %q, want %q", message, got, want)
		}
	}
}
