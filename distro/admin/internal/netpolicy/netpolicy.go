// SPDX-License-Identifier: MPL-2.0

// Package netpolicy decides which peers may talk to the admin backend.
//
// By default the admin UI is reachable from the home network only: loopback,
// RFC 1918, link-local (169.254.0.0/16, fe80::/10: a laptop plugged straight
// into the NAS has nothing else), IPv6 unique local fc00::/7 and site-local
// fec0::/10.
//
// Carrier-grade NAT 100.64.0.0/10 is not the home network (BUG-048, as for
// the media server, ADR-0162): other subscribers of the provider live there,
// so a NAS that got a CGNAT address from its provider or an LTE router in
// bridge mode would show the login form to them. Tailscale and similar
// overlays use the same range; they are opened explicitly with extra
// networks (alpha-admin -allow-net 100.64.0.0/10).
package netpolicy

import (
	"fmt"
	"net"
	"net/netip"
	"strings"
)

// Zone is how public a peer address is.
type Zone int

const (
	// Invalid addresses: unspecified, multicast, broadcast, reserved.
	Invalid Zone = iota
	// Loopback is this device.
	Loopback
	// LAN is the home network (see the package docs).
	LAN
	// Public is everything else.
	Public
)

func (z Zone) String() string {
	switch z {
	case Loopback:
		return "loopback"
	case LAN:
		return "lan"
	case Public:
		return "public"
	default:
		return "invalid"
	}
}

var (
	ula       = netip.MustParsePrefix("fc00::/7")
	siteLocal = netip.MustParsePrefix("fec0::/10")
)

// Classify returns the zone of ip. IPv4-mapped IPv6 addresses are classified
// as the IPv4 address they carry.
func Classify(ip netip.Addr) Zone {
	ip = ip.Unmap()
	if !ip.IsValid() || ip.IsUnspecified() || ip.IsMulticast() {
		return Invalid
	}
	if ip.Is4() {
		b := ip.As4()
		if b == [4]byte{255, 255, 255, 255} || b[0] == 0 || b[0] >= 240 {
			return Invalid
		}
	}
	switch {
	case ip.IsLoopback():
		return Loopback
	case ip.IsPrivate(), ip.IsLinkLocalUnicast(), ula.Contains(ip), siteLocal.Contains(ip):
		return LAN
	}
	return Public
}

// Allowed reports whether a peer at addr may connect: loopback and LAN
// peers, peers inside one of the extra networks, and with allowPublic
// everybody but invalid addresses.
func Allowed(addr net.Addr, allowPublic bool, extra ...netip.Prefix) bool {
	ap, ok := addrPort(addr)
	if !ok {
		// Unix sockets and the like: local by construction.
		_, unix := addr.(*net.UnixAddr)
		return unix
	}
	ip := ap.Addr().Unmap()
	switch Classify(ip) {
	case Loopback, LAN:
		return true
	case Public:
		if allowPublic {
			return true
		}
		for _, p := range extra {
			if p.Contains(ip) {
				return true
			}
		}
	}
	return false
}

// ParseNetworks parses a comma- or space-separated list of extra networks in
// CIDR notation ("100.64.0.0/10, fd7a:115c:a1e0::/48"); a bare address is a
// single host. An empty list is fine. The default route (/0) is refused:
// that is what -allow-public is for, explicitly.
func ParseNetworks(s string) ([]netip.Prefix, error) {
	var out []netip.Prefix
	for _, f := range strings.FieldsFunc(s, func(r rune) bool { return r == ',' || r == ' ' || r == '\t' || r == '\n' }) {
		var p netip.Prefix
		var err error
		if strings.Contains(f, "/") {
			p, err = netip.ParsePrefix(f)
		} else {
			var a netip.Addr
			a, err = netip.ParseAddr(f)
			if err == nil {
				a = a.Unmap()
				p = netip.PrefixFrom(a, a.BitLen())
			}
		}
		if err != nil {
			return nil, fmt.Errorf("network %q: %w", f, err)
		}
		if p.Addr().Is4In6() {
			return nil, fmt.Errorf("network %q: use the IPv4 form", f)
		}
		if p.Bits() == 0 {
			return nil, fmt.Errorf("network %q opens every address: use -allow-public", f)
		}
		out = append(out, p.Masked())
	}
	return out, nil
}

func addrPort(addr net.Addr) (netip.AddrPort, bool) {
	switch a := addr.(type) {
	case *net.TCPAddr:
		return a.AddrPort(), true
	case *net.UDPAddr:
		return a.AddrPort(), true
	}
	if addr == nil {
		return netip.AddrPort{}, false
	}
	ap, err := netip.ParseAddrPort(addr.String())
	return ap, err == nil
}

// Listener drops connections from peers that are not allowed before any byte
// (and any TLS handshake) is exchanged. Extra are networks allowed on top of
// the LAN (Tailscale and the like). Rejected is called for each dropped peer
// (may be nil).
type Listener struct {
	net.Listener
	AllowPublic bool
	Extra       []netip.Prefix
	Rejected    func(net.Addr)
}

// Accept returns the next allowed connection.
func (l *Listener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		if Allowed(c.RemoteAddr(), l.AllowPublic, l.Extra...) {
			return c, nil
		}
		if l.Rejected != nil {
			l.Rejected(c.RemoteAddr())
		}
		_ = c.Close()
	}
}
