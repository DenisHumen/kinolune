// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// DIST-081: the test notice of the page arrives only where alpha-notify (Rust)
// gets through too. Its own tests have the same servers.
func TestOnlyWhatAlphaNotifyAccepts(t *testing.T) {
	t.Setenv("GODEBUG", "rsa1024min=0")
	curve := func(c elliptic.Curve) crypto.Signer {
		k, err := ecdsa.GenerateKey(c, rand.Reader)
		if err != nil {
			t.Fatal(err)
		}
		return k
	}
	short, err := rsa.GenerateKey(rand.Reader, 1024)
	if err != nil {
		t.Fatal(err)
	}
	type pair struct {
		cert *x509.Certificate
		key  crypto.Signer
	}
	issue := func(key crypto.Signer, ca bool, by *pair) pair {
		x := &x509.Certificate{
			SerialNumber: big.NewInt(time.Now().UnixNano()), IPAddresses: []net.IP{net.IPv4(127, 0, 0, 1)},
			NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), IsCA: ca, BasicConstraintsValid: true,
		}
		if by == nil {
			by = &pair{x, key}
		}
		der, err := x509.CreateCertificate(rand.Reader, x, by.cert, key.Public(), by.key)
		if err != nil {
			t.Fatal(err)
		}
		c, err := x509.ParseCertificate(der)
		if err != nil {
			t.Fatal(err)
		}
		return pair{c, key}
	}
	home := issue(curve(elliptic.P256()), true, nil)
	own := issue(curve(elliptic.P256()), true, nil)
	for name, tc := range map[string]struct {
		server, trusted pair
		suites          []uint16
		want            string
	}{
		"its own, calls itself an authority": {server: own, trusted: own},
		"another one is trusted":             {server: own, trusted: home, want: "tls"},
		"signed at home":                     {server: issue(curve(elliptic.P384()), false, &home), trusted: home},
		"signed at home, an authority":       {server: issue(curve(elliptic.P256()), true, &home), trusted: home, want: "tls"},
		"a short key":                        {server: issue(short, false, &home), trusted: home, want: "tls"},
		"a curve alpha-notify has not":       {server: issue(curve(elliptic.P521()), false, &home), trusted: home, want: "tls"},
		"old ciphers only":                   {server: own, trusted: own, suites: []uint16{tls.TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA}, want: "connect"},
	} {
		came := 0
		s := httptest.NewUnstartedServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { came++ }))
		s.Config.ErrorLog = log.New(io.Discard, "", 0)
		s.TLS = &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{tc.server.cert.Raw}, PrivateKey: tc.server.key}}, CipherSuites: tc.suites}
		if tc.suites != nil {
			s.TLS.MaxVersion = tls.VersionTLS12
		}
		s.StartTLS()
		roots := x509.NewCertPool()
		roots.AddCert(tc.trusted.cert)
		err := Out{Roots: roots}.Test(t.Context(), Settings{Ntfy: s.URL + "/t"}, ByNtfy, "en", "nas")
		s.Close()
		if got := Reason(err); got != tc.want || (came == 1) != (tc.want == "") {
			t.Errorf("%s: %q, want %q, %d came: %v", name, got, tc.want, came, err)
		}
	}
}
