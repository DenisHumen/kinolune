// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"net"
	"time"
)

// OpNetProbe tells whether the internet can be reached without name servers
// (DIST-071). The daemon may talk to the home network only, so the helper
// that carries copies to the internet asks. It takes no address from anybody.
const OpNetProbe = "net_probe"

// NetProbe is the answer.
type NetProbe struct {
	OK bool `json:"ok"`
	MS int  `json:"ms,omitempty"`
}

// Public name servers of three companies: their addresses do not change, and
// one of them may be blocked. Nothing is sent, the connection is closed.
var probeAddresses = []string{"9.9.9.9:443", "1.1.1.1:443", "8.8.8.8:443"}

func probeInternet(ctx context.Context, addresses []string) *NetProbe {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	began := time.Now()
	got := make(chan int, len(addresses))
	for _, a := range addresses {
		go func() {
			c, err := (&net.Dialer{}).DialContext(ctx, "tcp", a)
			if err != nil {
				got <- -1
				return
			}
			ms := int(time.Since(began).Milliseconds())
			c.Close()
			got <- max(ms, 1)
		}()
	}
	for range addresses {
		if ms := <-got; ms > 0 {
			return &NetProbe{OK: true, MS: ms}
		}
	}
	return &NetProbe{}
}
