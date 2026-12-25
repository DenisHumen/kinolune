// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// Warnings about a place.
const (
	WarnHTTP        = "http"                // the connection is not encrypted
	WarnUnversioned = "unversioned"         // a deleted copy is gone at once
	WarnCanDelete   = "can_delete_versions" // this key can delete it for good
)

// s3probe asks what the key could do in the wrong hands: it writes a file
// and deletes that version of it. Who takes over the NAS has this key; the
// copies outlive them only if it cannot remove versions.
func (m *Manager) s3probe(ctx context.Context, t Target, sec Secret) ([]string, error) {
	var warn []string
	if strings.HasPrefix(t.Endpoint, "http://") {
		warn = append(warn, WarnHTTP)
	}
	path := "/" + t.Bucket + "/" + t.Prefix + "/kinolune-probe-" + newID()
	resp, err := m.s3do(ctx, t, sec, http.MethodPut, path, "")
	if err != nil {
		return nil, failed(FailNetwork, "%w", err)
	}
	switch {
	case resp.StatusCode == http.StatusNotFound:
		return nil, failed(FailMissing, "no bucket %q", t.Bucket)
	case resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusUnauthorized:
		return nil, failed(FailAuth, "the key may not write to bucket %q", t.Bucket)
	case resp.StatusCode/100 != 2:
		return nil, failed(FailOther, "the storage answered %s", resp.Status)
	}
	version := resp.Header.Get("X-Amz-Version-Id")
	if version == "" || version == "null" {
		_, _ = m.s3do(ctx, t, sec, http.MethodDelete, path, "")
		return append(warn, WarnUnversioned), nil
	}
	resp, err = m.s3do(ctx, t, sec, http.MethodDelete, path, "versionId="+url.QueryEscape(version))
	if err != nil {
		return nil, failed(FailNetwork, "%w", err)
	}
	if resp.StatusCode/100 == 2 {
		return append(warn, WarnCanDelete), nil
	}
	// Refused, as it should be: only hide the file.
	_, _ = m.s3do(ctx, t, sec, http.MethodDelete, path, "")
	return warn, nil
}

// s3reach: the storage answers, whatever it says. restic itself goes on
// trying for a quarter of an hour, which is right in the middle of a copy and
// far too long before one: the owner would look at "copying" all that time.
func (m *Manager) s3reach(ctx context.Context, t Target, sec Secret) error {
	var err error
	for _, wait := range []time.Duration{0, 5 * time.Second, 15 * time.Second} {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(wait):
		}
		if _, err = m.s3do(ctx, t, sec, http.MethodHead, "/"+t.Bucket, ""); err == nil {
			return nil
		}
	}
	return failed(FailNetwork, "%w", err)
}

// s3do sends one empty request signed with AWS Signature Version 4.
func (m *Manager) s3do(ctx context.Context, t Target, sec Secret, method, path, query string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, method, strings.TrimSuffix(t.Endpoint, "/")+path, nil)
	if err != nil {
		return nil, err
	}
	req.URL.RawQuery = strings.ReplaceAll(query, "+", "%20")
	sign(req, sec, t.Region, m.now().UTC())
	client := &http.Client{Timeout: 30 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64<<10))
	resp.Body.Close()
	return resp, nil
}

func sign(req *http.Request, sec Secret, region string, now time.Time) {
	if region == "" {
		region = "us-east-1"
	}
	empty := hex.EncodeToString(sha256.New().Sum(nil))
	stamp, day := now.Format("20060102T150405Z"), now.Format("20060102")
	req.Header.Set("X-Amz-Date", stamp)
	req.Header.Set("X-Amz-Content-Sha256", empty)
	const signed = "host;x-amz-content-sha256;x-amz-date"
	canonical := strings.Join([]string{req.Method, req.URL.EscapedPath(), req.URL.RawQuery,
		"host:" + req.URL.Host, "x-amz-content-sha256:" + empty, "x-amz-date:" + stamp, "", signed, empty}, "\n")
	scope := day + "/" + region + "/s3/aws4_request"
	sum := sha256.Sum256([]byte(canonical))
	mac := func(key []byte, s string) []byte {
		h := hmac.New(sha256.New, key)
		h.Write([]byte(s))
		return h.Sum(nil)
	}
	k := mac(mac(mac(mac([]byte("AWS4"+sec.SecretKey), day), region), "s3"), "aws4_request")
	sig := hex.EncodeToString(mac(k, "AWS4-HMAC-SHA256\n"+stamp+"\n"+scope+"\n"+hex.EncodeToString(sum[:])))
	req.Header.Set("Authorization", fmt.Sprintf("AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s", sec.AccessKey, scope, signed, sig))
}
