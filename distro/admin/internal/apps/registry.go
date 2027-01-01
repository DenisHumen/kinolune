// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

// Registry asks registries of images which image a tag is today. Podman can
// tell it only by fetching the image.
type Registry struct {
	HTTP *http.Client
	// Scheme for tests; "" is https.
	Scheme string
}

const manifestTypes = "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"

var challengeRE = regexp.MustCompile(`([a-z]+)="([^"]*)"`)

// ErrNoImage: the registry says there is no such image (or not for us).
var ErrNoImage = errors.New("no such image")

// Digest of the image that the tag names now.
func (r Registry) Digest(ctx context.Context, image string) (string, error) {
	full := FullImage(image)
	if _, d, ok := strings.Cut(full, "@"); ok {
		return d, nil
	}
	host, rest, _ := strings.Cut(full, "/")
	i := strings.LastIndex(rest, ":")
	repo, tag := rest[:i], rest[i+1:]
	if host == "docker.io" {
		host = "registry-1.docker.io"
	}
	scheme := r.Scheme
	if scheme == "" {
		scheme = "https"
	}
	u := scheme + "://" + host + "/v2/" + repo + "/manifests/" + url.PathEscape(tag)
	resp, err := r.do(ctx, http.MethodHead, u, "")
	if err != nil {
		return "", err
	}
	resp.Body.Close()
	if resp.StatusCode == http.StatusUnauthorized {
		token, err := r.token(ctx, scheme, resp.Header.Get("WWW-Authenticate"), repo)
		if err != nil {
			return "", err
		}
		if resp, err = r.do(ctx, http.MethodHead, u, token); err != nil {
			return "", err
		}
		resp.Body.Close()
	}
	switch resp.StatusCode {
	case http.StatusOK:
	case http.StatusNotFound, http.StatusUnauthorized, http.StatusForbidden:
		return "", fmt.Errorf("%w: %s", ErrNoImage, full)
	default:
		return "", fmt.Errorf("%s: %s", full, resp.Status)
	}
	d := resp.Header.Get("Docker-Content-Digest")
	if !digestRE.MatchString(d) {
		return "", fmt.Errorf("%s: the registry tells no digest", full)
	}
	return d, nil
}

func (r Registry) do(ctx context.Context, method, u, token string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, method, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", manifestTypes)
	req.Header.Set("User-Agent", "KinoluneOS")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	c := r.HTTP
	if c == nil {
		c = &http.Client{Timeout: 30 * time.Second}
	}
	return c.Do(req)
}

// token for reading one public image.
func (r Registry) token(ctx context.Context, scheme, challenge, repo string) (string, error) {
	part := map[string]string{}
	for _, m := range challengeRE.FindAllStringSubmatch(challenge, -1) {
		part[m[1]] = m[2]
	}
	realm, err := url.Parse(part["realm"])
	if err != nil || realm.Scheme != scheme || realm.Host == "" {
		return "", errors.New("the registry asks for an unknown sign-in")
	}
	q := realm.Query()
	if part["service"] != "" {
		q.Set("service", part["service"])
	}
	q.Set("scope", "repository:"+repo+":pull")
	realm.RawQuery = q.Encode()
	resp, err := r.do(ctx, http.MethodGet, realm.String(), "")
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		return "", ErrNoImage
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("sign-in of the registry: %s", resp.Status)
	}
	var out struct {
		Token  string `json:"token"`
		Access string `json:"access_token"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&out); err != nil {
		return "", err
	}
	if out.Token == "" {
		out.Token = out.Access
	}
	return out.Token, nil
}
