// SPDX-License-Identifier: MPL-2.0

package nodes

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"errors"
	"net"
	"net/http"
	"slices"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/tlscert"
)

// Protocol is the ALPN name of the talk between servers. Browsers never offer
// it, so they are never asked for a certificate.
const Protocol = "kinolune-node/1"

// ErrOther: the answering computer has another certificate than expected.
var ErrOther = errors.New("another computer answers at this address")

func newID() string {
	b := make([]byte, 12)
	_, _ = rand.Read(b) // never fails on Linux
	return hex.EncodeToString(b)
}

// ServerTLS lets servers in beside the browsers of base.
func ServerTLS(base *tls.Config) *tls.Config {
	node := base.Clone()
	node.NextProtos = []string{Protocol}
	node.MinVersion = tls.VersionTLS13
	// Who it is, is decided by the fingerprint, request by request.
	node.ClientAuth = tls.RequireAnyClientCert
	out := base.Clone()
	out.GetConfigForClient = func(h *tls.ClientHelloInfo) (*tls.Config, error) {
		if slices.Contains(h.SupportedProtos, Protocol) {
			return node, nil
		}
		return nil, nil
	}
	return out
}

// Peer is the fingerprint of the server on the other end of r, "" when r does
// not come from a server.
func Peer(r *http.Request) string {
	if r.TLS == nil || r.TLS.NegotiatedProtocol != Protocol || len(r.TLS.PeerCertificates) == 0 {
		return ""
	}
	return tlscert.Fingerprint(r.TLS.PeerCertificates[0].Raw)
}

// dialer opens connections to one server. want "" takes any certificate and
// reports it through seen: only for the first meeting, which the code settles.
func dialer(cert tls.Certificate, want string, seen func(fp string)) func(ctx context.Context, network, addr string) (net.Conn, error) {
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		d := tls.Dialer{
			NetDialer: &net.Dialer{Timeout: 4 * time.Second, KeepAlive: 15 * time.Second},
			Config: &tls.Config{
				Certificates: []tls.Certificate{cert},
				MinVersion:   tls.VersionTLS13,
				NextProtos:   []string{Protocol},
				// Not skipped but done by VerifyConnection: self-signed
				// certificates known by their fingerprint.
				InsecureSkipVerify: true, //nolint:gosec
				VerifyConnection: func(cs tls.ConnectionState) error {
					if cs.NegotiatedProtocol != Protocol {
						return ErrNotKinolune
					}
					fp := tlscert.Fingerprint(leaf(cs.PeerCertificates))
					if want != "" && fp != want {
						return ErrOther
					}
					if seen != nil {
						seen(fp)
					}
					return nil
				},
			},
		}
		return d.DialContext(ctx, network, addr)
	}
}

func leaf(certs []*x509.Certificate) []byte {
	if len(certs) == 0 {
		return nil
	}
	return certs[0].Raw
}
