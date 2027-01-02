// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"mime"
	"net"
	"net/http"
	"net/mail"
	"net/smtp"
	"net/textproto"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Out goes to the outside. Roots: nil for those of the system (tests).
type Out struct {
	Roots *x509.CertPool
}

// Reason why nothing went out, for the pages: auth (the name or password of
// the box), address (the service refused the letter), connect, tls, failed.
func Reason(err error) string {
	var said *textproto.Error
	var dial *net.OpError
	var dns *net.DNSError
	var cert *tls.CertificateVerificationError
	var record tls.RecordHeaderError
	switch {
	case err == nil:
		return ""
	case errors.As(err, &said) && (said.Code == 530 || said.Code == 534 || said.Code == 535):
		return "auth"
	case errors.As(err, &said) && said.Code >= 550 && said.Code <= 554:
		return "address"
	case errors.As(err, &cert), errors.As(err, &record), errors.Is(err, errPlain):
		return "tls"
	case errors.As(err, &dns), errors.As(err, &dial), errors.Is(err, context.DeadlineExceeded):
		return "connect"
	}
	return "failed"
}

// tls speaks with no server that alpha-notify would refuse. It is written in
// Rust (distro/notify) and sends the notices, this here only the test: a test
// that arrives must not promise what then does not come (DIST-081).
func (o Out) tls() *tls.Config {
	return &tls.Config{
		RootCAs:          o.Roots,
		MinVersion:       tls.VersionTLS12,
		CurvePreferences: []tls.CurveID{tls.X25519, tls.CurveP256, tls.CurveP384},
		CipherSuites: []uint16{
			tls.TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, tls.TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
			tls.TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256, tls.TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
			tls.TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256, tls.TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
		},
		// Besides all checks of crypto/tls.
		VerifyConnection: func(s tls.ConnectionState) error {
			if slices.ContainsFunc(s.VerifiedChains, accepted) {
				return nil
			}
			return &tls.CertificateVerificationError{UnverifiedCertificates: s.PeerCertificates, Err: errors.New("alpha-notify would refuse this certificate")}
		},
	}
}

// accepted: the server is no authority, unless its own certificate is a trusted
// one, and alpha-notify can check every signature.
func accepted(chain []*x509.Certificate) bool {
	if len(chain) > 1 && chain[0].IsCA {
		return false
	}
	return !slices.ContainsFunc(chain, func(c *x509.Certificate) bool {
		switch key := c.PublicKey.(type) {
		case *rsa.PublicKey:
			return key.N.BitLen() < 2048 || key.N.BitLen() > 8192
		case *ecdsa.PublicKey:
			return key.Curve != elliptic.P256() && key.Curve != elliptic.P384()
		case ed25519.PublicKey:
			return false
		}
		return true
	})
}

var errPlain = errors.New("the mail server does not encrypt the connection")

// Letter sends text from the box m. The connection is always encrypted: port
// 465 from the start, any other by STARTTLS, and without it nothing is said.
func (o Out) Letter(ctx context.Context, m Mail, subject, text, host string) error {
	return o.deliver(ctx, m, m.Port == 465, subject, text, host)
}

func (o Out) deliver(ctx context.Context, m Mail, atOnce bool, subject, text, host string) error {
	ctx, cancel := context.WithTimeout(ctx, 40*time.Second)
	defer cancel()
	conf := o.tls()
	conf.ServerName = m.Host
	conn, err := (&net.Dialer{}).DialContext(ctx, "tcp", net.JoinHostPort(m.Host, strconv.Itoa(m.Port)))
	if err != nil {
		return err
	}
	defer conn.Close()
	if end, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(end)
	}
	if atOnce {
		t := tls.Client(conn, conf)
		if err := t.HandshakeContext(ctx); err != nil {
			return err
		}
		conn = t
	}
	c, err := smtp.NewClient(conn, m.Host)
	if err != nil {
		return err
	}
	defer c.Close()
	if _, ok := conn.(*tls.Conn); !ok {
		if ok, _ := c.Extension("STARTTLS"); !ok {
			return errPlain
		}
		if err := c.StartTLS(conf); err != nil {
			return err
		}
	}
	auth := smtp.PlainAuth("", m.User, m.Password, m.Host)
	if _, ways := c.Extension("AUTH"); !strings.Contains(" "+ways+" ", " PLAIN ") && strings.Contains(" "+ways+" ", " LOGIN ") {
		auth = loginAuth{m.User, m.Password}
	}
	if err := c.Auth(auth); err != nil {
		return err
	}
	// Services send only from the box that signed in.
	from := m.User
	if a, err := mail.ParseAddress(from); err != nil || a.Address != from {
		from = m.To
	}
	if err := c.Mail(from); err != nil {
		return err
	}
	if err := c.Rcpt(m.To); err != nil {
		return err
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	if _, err := w.Write(letter(from, m.To, subject, text, host, time.Now())); err != nil {
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	_ = c.Quit()
	return nil
}

func letter(from, to, subject, text, host string, now time.Time) []byte {
	id := make([]byte, 12)
	_, _ = rand.Read(id)
	var b bytes.Buffer
	line := func(k, v string) {
		fmt.Fprintf(&b, "%s: %s\r\n", k, strings.NewReplacer("\r", " ", "\n", " ").Replace(v))
	}
	line("From", (&mail.Address{Name: "Kinolune OS " + host, Address: from}).String())
	line("To", "<"+to+">")
	line("Subject", mime.BEncoding.Encode("utf-8", subject))
	line("Date", now.Format(time.RFC1123Z))
	line("Message-ID", "<"+hex.EncodeToString(id)+from[strings.LastIndex(from, "@"):]+">")
	line("Auto-Submitted", "auto-generated")
	line("MIME-Version", "1.0")
	line("Content-Type", "text/plain; charset=utf-8")
	line("Content-Transfer-Encoding", "base64")
	b.WriteString("\r\n")
	enc := base64.StdEncoding.EncodeToString([]byte(strings.ReplaceAll(text, "\n", "\r\n")))
	for len(enc) > 76 {
		b.WriteString(enc[:76] + "\r\n")
		enc = enc[76:]
	}
	b.WriteString(enc + "\r\n")
	return b.Bytes()
}

// loginAuth is for services without PLAIN. smtp.Client calls it only after
// the connection is encrypted (Letter).
type loginAuth struct{ user, password string }

func (a loginAuth) Start(s *smtp.ServerInfo) (string, []byte, error) {
	if !s.TLS {
		return "", nil, errPlain
	}
	return "LOGIN", nil, nil
}

func (a loginAuth) Next(ask []byte, more bool) ([]byte, error) {
	switch {
	case !more:
		return nil, nil
	case strings.HasPrefix(strings.ToLower(string(ask)), "user"):
		return []byte(a.user), nil
	}
	return []byte(a.password), nil
}

// Ntfy posts n to an ntfy topic URL (https://ntfy.sh/<topic> or one's own
// server), worded in lang.
func (o Out) Ntfy(ctx context.Context, url string, n Notice, lang string) error {
	title, body := Text(n, lang)
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, strings.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Title", mime.BEncoding.Encode("utf-8", title))
	prio := map[string]string{Critical: "urgent", Warning: "high", Info: "default"}[n.Level]
	req.Header.Set("Priority", prio)
	req.Header.Set("Tags", "kinolune,"+n.Level)
	client := &http.Client{Transport: &http.Transport{TLSClientConfig: o.tls(), Proxy: http.ProxyFromEnvironment}}
	defer client.CloseIdleConnections()
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("ntfy: %s", resp.Status)
	}
	return nil
}
