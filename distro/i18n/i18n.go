// SPDX-License-Identifier: MPL-2.0

// Package i18n holds the strings of the server management interfaces: the web
// one (alpha-admin serves the files to the browser) and the terminal one
// (kinolune-console). One JSON file per language, flat keys, {name}
// placeholders; keys only the terminal uses start with "tui.". Plural keys
// have the four forms .one .few .many .other in every language.
package i18n

import (
	"embed"
	"encoding/json"
	"fmt"
	"strings"
)

//go:embed ru.json en.json uk.json
var files embed.FS

// Langs are the languages with a file.
var Langs = []string{"ru", "en", "uk"}

// Names are the languages in their own words.
var Names = map[string]string{"ru": "Русский", "en": "English", "uk": "Українська"}

// File is the JSON file of a language ("ru.json").
func File(name string) ([]byte, bool) {
	b, err := files.ReadFile(name)
	return b, err == nil
}

// Dict is one language.
type Dict struct {
	Lang string
	m    map[string]string
}

var dicts = func() map[string]*Dict {
	out := map[string]*Dict{}
	for _, l := range Langs {
		b, _ := File(l + ".json")
		d := &Dict{Lang: l}
		if err := json.Unmarshal(b, &d.m); err != nil {
			panic(fmt.Sprintf("i18n/%s.json: %v", l, err))
		}
		out[l] = d
	}
	return out
}()

// Load returns the dictionary of lang; ok is false when there is none.
func Load(lang string) (*Dict, bool) {
	d, ok := dicts[lang]
	return d, ok
}

// Match turns a locale ("uk_UA.UTF-8", "ru", "en-GB") into one of Langs, or "".
func Match(locale string) string {
	base := strings.ToLower(locale)
	if i := strings.IndexAny(base, "_-.@"); i >= 0 {
		base = base[:i]
	}
	if _, ok := dicts[base]; ok {
		return base
	}
	return ""
}

// Has tells whether key exists.
func (d *Dict) Has(key string) bool { _, ok := d.m[key]; return ok }

// Keys calls fn for every key and text (tests).
func (d *Dict) Keys(fn func(key, text string)) {
	for k, v := range d.m {
		fn(k, v)
	}
}

// SystemPool is the system disk where the name of a pool is expected
// (distro/admin/internal/snapshots); people read «System disk».
const SystemPool = "@system"

// T is the text of key with {name} replaced from the name, value pairs in kv.
// A missing key is returned as it is, like in the browser.
func (d *Dict) T(key string, kv ...any) string {
	s, ok := d.m[key]
	if !ok {
		return key
	}
	if len(kv) == 0 {
		return s
	}
	pairs := make([]string, 0, len(kv))
	for i := 0; i+1 < len(kv); i += 2 {
		v := fmt.Sprint(kv[i+1])
		if v == SystemPool {
			v = d.m["pool.system"]
		}
		pairs = append(pairs, "{"+fmt.Sprint(kv[i])+"}", v)
	}
	// One pass: a value that itself contains "{x}" is never expanded.
	return strings.NewReplacer(pairs...).Replace(s)
}

// N is T of the plural form of key for n, with {n} filled in.
func (d *Dict) N(key string, n int, kv ...any) string {
	return d.T(key+"."+plural(d.Lang, n), append([]any{"n", n}, kv...)...)
}

// plural is the CLDR category of the integer n.
func plural(lang string, n int) string {
	if n < 0 {
		n = -n
	}
	if lang == "en" {
		if n == 1 {
			return "one"
		}
		return "other"
	}
	d, h := n%10, n%100
	switch {
	case d == 1 && h != 11:
		return "one"
	case d >= 2 && d <= 4 && (h < 12 || h > 14):
		return "few"
	}
	return "many"
}
