// SPDX-License-Identifier: MPL-2.0

package webui

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// The embedded tokens.css must equal the generated one (go:embed cannot reach
// outside the module, so it is a copy).
func TestTokensUpToDate(t *testing.T) {
	gen, err := os.ReadFile(filepath.Join("..", "..", "..", "..", "design", "tokens", "generated", "web", "tokens.css"))
	if err != nil {
		t.Skipf("design tokens not found: %v", err)
	}
	got, _ := File("tokens.css")
	if string(got) != string(gen) {
		t.Fatal("static/tokens.css differs from design/tokens/generated/web/tokens.css: run `just design tokens`")
	}
	if !strings.Contains(string(gen), `[data-palette="bordeaux-graphite"]`) {
		t.Fatal("tokens.css has no bordeaux-graphite palette")
	}
}

func styles() (names []string) {
	for _, name := range Names() {
		if strings.HasSuffix(name, ".css") && name != "tokens.css" {
			names = append(names, name)
		}
	}
	return names
}

// Colours only through semantic tokens, so the palette can be swapped.
// color-mix() of tokens is allowed (DIST-040): it follows the palette; a
// literal inside it is still caught by the hex and rgb/hsl/oklch patterns.
func TestNoColorLiterals(t *testing.T) {
	lit := regexp.MustCompile(`#[0-9a-fA-F]{3,8}\b|\b(rgba?|hsla?|oklch)\(|:\s*(white|black)\b`)
	tokens, _ := File("tokens.css")
	known := string(tokens)
	for _, name := range styles() {
		css, _ := File(name)
		known += string(css)
	}
	for _, name := range styles() {
		css, _ := File(name)
		for i, line := range strings.Split(string(css), "\n") {
			if lit.MatchString(line) {
				t.Errorf("%s:%d has a colour literal: %s", name, i+1, strings.TrimSpace(line))
			}
		}
		for _, v := range regexp.MustCompile(`var\((--[a-z0-9-]+)\)`).FindAllStringSubmatch(string(css), -1) {
			if !strings.Contains(known, v[1]+":") && !strings.Contains(known, v[1]+" :") && !setByScript(v[1]) {
				t.Errorf("%s uses %s, which no style defines", name, v[1])
			}
		}
	}
}

// Before Chrome 122 and Safari 17.4 ::backdrop does not inherit the variables of
// :root: without a second value the page behind a window stays bright.
func TestBackdropHasFallback(t *testing.T) {
	bare := regexp.MustCompile(`::backdrop\s*\{[^}]*var\(--[a-z0-9-]+\)`)
	for _, name := range styles() {
		css, _ := File(name)
		if m := bare.Find(css); m != nil {
			t.Errorf("%s: a variable without a second value in %s", name, m)
		}
	}
}

// setByScript tells whether a module sets the custom property with setProperty.
func setByScript(prop string) bool {
	for _, name := range Names() {
		if b, _ := File(name); strings.HasSuffix(name, ".js") && strings.Contains(string(b), prop) {
			return true
		}
	}
	return false
}

// A style that index.html does not link does nothing, a link to a missing one is an error in the browser.
func TestStylesLinked(t *testing.T) {
	index, _ := File("index.html")
	for _, name := range append(styles(), "tokens.css") {
		if !strings.Contains(string(index), `href="/static/`+name+`"`) {
			t.Errorf("index.html does not link %s", name)
		}
	}
	for _, m := range regexp.MustCompile(`(?:href|src)="/static/([^"]+)"`).FindAllStringSubmatch(string(index), -1) {
		if _, ok := File(m[1]); !ok && !strings.HasPrefix(m[1], "fonts/") {
			t.Errorf("index.html links %s, which is missing", m[1])
		}
	}
}

// The judgement of what is wrong is plain JavaScript without a page, so node can test it.
func TestPages(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	if out, err := exec.Command(node, "--test", "health_test.mjs", "dom_test.mjs", "store_test.mjs", "left_test.mjs", "pages_test.mjs").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
}

func TestMatch(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("node is not installed")
	}
	if out, err := exec.Command(node, "--test", "match_test.mjs").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
}

// What people call an action is kept beside the search, the action itself in its
// page: a renamed action would silently lose its words.
func TestSearchKnowsItsActions(t *testing.T) {
	code, err := os.ReadFile("static/js/find.js")
	if err != nil {
		t.Fatal(err)
	}
	var pages strings.Builder
	files, _ := filepath.Glob("static/js/pages/*.js")
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		pages.Write(b)
	}
	found := regexp.MustCompile(`'([a-z]+)/([a-z-]+)': '`).FindAllStringSubmatch(string(code), -1)
	if len(found) < 30 {
		t.Fatalf("only %d actions have words", len(found))
	}
	for _, m := range found {
		if !strings.Contains(pages.String(), "register('"+m[1]+"'") || !regexp.MustCompile(`(id: |act\()'`+m[2]+`'`).MatchString(pages.String()) {
			t.Errorf("no action %s/%s", m[1], m[2])
		}
	}
}

// The CSP is default-src 'self': no inline scripts, styles or remote URLs.
func TestNoInlineCodeOrCDN(t *testing.T) {
	for _, name := range Names() {
		b, _ := File(name)
		s := string(b)
		if strings.HasSuffix(name, ".html") {
			if regexp.MustCompile(`<script(?:\s[^>]*)?>\s*[^<\s]`).MatchString(s) && !strings.Contains(s, "src=") {
				t.Errorf("%s: inline script", name)
			}
			if strings.Contains(s, "style=") || strings.Contains(s, "<style") {
				t.Errorf("%s: inline style", name)
			}
		}
		if strings.HasSuffix(name, ".js") || strings.HasSuffix(name, ".css") || strings.HasSuffix(name, ".html") {
			for _, m := range regexp.MustCompile(`(?:src|href|import|from|url\()\s*=?\s*['"(]?(https?:)?//[^'")\s]+`).FindAllString(s, -1) {
				if !strings.Contains(m, "github.com/DenisHumen/kinolune/releases") {
					t.Errorf("%s: remote resource %q", name, m)
				}
			}
			if strings.Contains(s, "setAttribute('style'") || strings.Contains(s, ".innerHTML = ") && name != "js/dom.js" {
				t.Errorf("%s: inline style attribute or innerHTML", name)
			}
		}
	}
}

func loadDict(t *testing.T, lang string) map[string]string {
	t.Helper()
	b, ok := File("i18n/" + lang + ".json")
	if !ok {
		t.Fatalf("i18n/%s.json is missing", lang)
	}
	var d map[string]string
	if err := json.Unmarshal(b, &d); err != nil {
		t.Fatalf("i18n/%s.json: %v", lang, err)
	}
	return d
}

// Every key the code uses exists in ru (the fallback), and en/uk have exactly
// the same keys and placeholders.
func TestI18nComplete(t *testing.T) {
	ru := loadDict(t, "ru")
	used := map[string]bool{}
	keyRe := regexp.MustCompile(`\bt\('([a-z0-9_.-]+)'|title: '([a-z0-9_.-]+)'|'((?:users)\.(?:grant|revoke)(?:_text)?)'`)
	for _, name := range Names() {
		if !strings.HasSuffix(name, ".js") {
			continue
		}
		b, _ := File(name)
		for _, m := range keyRe.FindAllStringSubmatch(string(b), -1) {
			for _, k := range m[1:] {
				if k != "" {
					used[k] = true
				}
			}
		}
	}
	// Keys built at run time from API values (openapi.yaml and alpha-updated enums).
	dyn := map[string][]string{
		"upd.state.":   {"up-to-date", "available", "downloaded", "staged", "rollback-queued", "unknown"},
		"upd.op.":      {"check", "download", "apply", "switch", "rollback"},
		"upd.err.":     {"version-replaced", "version-withdrawn", "version-older", "channel-empty"},
		"upd.result.":  {"pending", "booted", "not-booted", "rolled-back"},
		"upd.channel.": {"stable", "beta"},
		"upd.auto.":    {"off", "download", "install"},
		"net.conn.":    {"none", "portal", "limited", "full", "unknown"},
		"disk.health.": {"ok", "warning", "failing", "unknown"},
		"fw.":          {"media", "smb", "discovery"},
		"power.":       {"reboot", "reboot_text", "reboot_going", "poweroff", "poweroff_text", "poweroff_going"},
		"err.":         {"bad_request", "unauthorized", "invalid_credentials", "not_admin", "locked", "csrf", "forbidden", "not_found", "conflict", "confirmation_invalid", "method_not_allowed", "unavailable", "update_agent_unavailable", "system", "timeout", "wrong_admin_password", "network", "address_invalid", "prefix_invalid", "gateway_invalid", "dns_invalid", "dns_required", "address_taken", "address_pending", "address_not_ready", "address_not_pending", "network_not_active"},
	}
	for p, vs := range dyn {
		for _, v := range vs {
			used[p+v] = true
		}
	}
	var missing []string
	for k := range used {
		if _, ok := ru[k]; !ok {
			missing = append(missing, k)
		}
	}
	sort.Strings(missing)
	if len(missing) > 0 {
		t.Errorf("ru.json misses %d keys: %v", len(missing), missing)
	}
	// Same keys and placeholders in every language: distro/i18n tests.
}

func TestServe(t *testing.T) {
	rec := httptest.NewRecorder()
	Index(rec, httptest.NewRequest("GET", "/", nil))
	if rec.Code != 200 || !strings.HasPrefix(rec.Header().Get("Content-Type"), "text/html") || !strings.Contains(rec.Body.String(), "/static/js/app.js") {
		t.Fatalf("index: %d %q", rec.Code, rec.Header().Get("Content-Type"))
	}
	rec = httptest.NewRecorder()
	Static(rec, httptest.NewRequest("GET", "/static/js/app.js", nil))
	if rec.Code != 200 || !strings.HasPrefix(rec.Header().Get("Content-Type"), "text/javascript") {
		t.Fatalf("app.js: %d %q", rec.Code, rec.Header().Get("Content-Type"))
	}
	etag := rec.Header().Get("ETag")
	req := httptest.NewRequest("GET", "/static/js/app.js", nil)
	req.Header.Set("If-None-Match", etag)
	rec = httptest.NewRecorder()
	Static(rec, req)
	if rec.Code != http.StatusNotModified {
		t.Fatalf("If-None-Match: %d", rec.Code)
	}
	for _, p := range []string{"/static/nope.js", "/static/index.html", "/static/../webui.go"} {
		rec = httptest.NewRecorder()
		Static(rec, httptest.NewRequest("GET", p, nil))
		if rec.Code != http.StatusNotFound {
			t.Errorf("%s: %d, want 404", p, rec.Code)
		}
	}
}

// A name that another module exports and this one uses without an import is an
// error only when the line runs: the page of a storage was empty for it (BUG-778).
func TestNamesAreImported(t *testing.T) {
	export := regexp.MustCompile(`(?m)^export (?:async )?(?:const|let|function\*?|class) ([A-Za-z_$][\w$]*)`)
	call := regexp.MustCompile(`(^|[^.\w$#])([A-Za-z_$][\w$]*)\(`)
	// Comments of whole lines and plain strings have words that look like calls.
	noise := regexp.MustCompile(`(?m)/\*(?s:.*?)\*/|^\s*//.*$|\s//\s.*$|'(?:[^'\\\n]|\\.)*'`)
	src, exported := map[string]string{}, map[string]string{}
	for _, n := range Names() {
		if !strings.HasSuffix(n, ".js") {
			continue
		}
		b, _ := File(n)
		src[n] = string(b)
		for _, m := range export.FindAllStringSubmatch(src[n], -1) {
			exported[m[1]] = n
		}
	}
	for n, s := range src {
		s = noise.ReplaceAllString(s, "''")
		told := map[string]bool{}
		for _, m := range call.FindAllStringSubmatch(s, -1) {
			name := m[2]
			if exported[name] == "" || told[name] {
				continue
			}
			told[name] = true
			q := regexp.QuoteMeta(name)
			// Imported, declared, a parameter or a method: the name is there without a call too.
			if !regexp.MustCompile(`(^|[^.\w$])` + q + `([^\w$(]|$)|function\*? ` + q + `\(|(?m)^\s*(?:async )?` + q + `\([^)\n]*\) \{`).MatchString(s) {
				t.Errorf("%s calls %s of %s and does not import it", n, name, exported[name])
			}
		}
	}
}
