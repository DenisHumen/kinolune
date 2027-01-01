// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"net"
	"testing"
)

func TestProbeInternet(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	must(t, err)
	open := l.Addr().String()
	gone, err := net.Listen("tcp", "127.0.0.1:0")
	must(t, err)
	shut := gone.Addr().String()
	gone.Close()
	defer l.Close()
	if p := probeInternet(t.Context(), []string{shut, open}); !p.OK || p.MS < 1 {
		t.Errorf("%+v", p)
	}
	if p := probeInternet(t.Context(), []string{shut}); p.OK {
		t.Errorf("%+v", p)
	}
}
