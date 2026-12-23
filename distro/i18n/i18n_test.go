// SPDX-License-Identifier: MPL-2.0

package i18n

import (
	"regexp"
	"slices"
	"strings"
	"testing"
)

// The three files have the same keys and the same placeholders.
func TestSameKeysAndPlaceholders(t *testing.T) {
	ph := regexp.MustCompile(`\{\w+\}`)
	ru, _ := Load("ru")
	for _, l := range []string{"en", "uk"} {
		d, _ := Load(l)
		ru.Keys(func(k, v string) {
			if !d.Has(k) {
				t.Errorf("%s.json misses %s", l, k)
				return
			}
			a, b := ph.FindAllString(v, -1), ph.FindAllString(d.T(k), -1)
			slices.Sort(a)
			slices.Sort(b)
			if !slices.Equal(a, b) {
				t.Errorf("%s.json %s: placeholders %v, ru has %v", l, k, b, a)
			}
		})
		d.Keys(func(k, _ string) {
			if !ru.Has(k) {
				t.Errorf("%s.json has %s, ru.json does not", l, k)
			}
		})
	}
}

func TestPluralFormsComplete(t *testing.T) {
	for _, l := range Langs {
		d, _ := Load(l)
		d.Keys(func(k, _ string) {
			base, ok := strings.CutSuffix(k, ".few")
			if !ok {
				return
			}
			for _, f := range []string{"one", "many", "other"} {
				if !d.Has(base + "." + f) {
					t.Errorf("%s.json: %s has no form %s", l, base, f)
				}
			}
		})
	}
}

// One apostrophe in Ukrainian: the typographic one.
func TestApostrophe(t *testing.T) {
	uk, _ := Load("uk")
	uk.Keys(func(k, v string) {
		if strings.Contains(v, "'") {
			t.Errorf("uk.json %s: a straight apostrophe in %q", k, v)
		}
	})
}

func TestTextAndPlural(t *testing.T) {
	ru, _ := Load("ru")
	for n, want := range map[int]string{1: "1 диск", 3: "3 диска", 5: "5 дисков", 11: "11 дисков", 12: "12 дисков", 21: "21 диск", 114: "114 дисков"} {
		if got := ru.N("storage.drives_n", n); got != want {
			t.Errorf("%d: %q, want %q", n, got, want)
		}
	}
	en, _ := Load("en")
	if got := en.N("storage.drives_n", 1); !strings.HasPrefix(got, "1 ") || got == en.N("storage.drives_n", 2) {
		t.Errorf("en: %q", got)
	}
	// A value is never expanded again.
	if got := ru.T("pool.usage", "free", "{size}", "size", "1"); got != "свободно {size} из 1" {
		t.Errorf("%q", got)
	}
	if ru.T("no.such.key") != "no.such.key" {
		t.Error("a missing key is shown as it is")
	}
}

func TestMatch(t *testing.T) {
	for in, want := range map[string]string{"uk_UA.UTF-8": "uk", "ru": "ru", "en-GB": "en", "C.UTF-8": "", "de_DE": "", "": ""} {
		if got := Match(in); got != want {
			t.Errorf("%q: %q, want %q", in, got, want)
		}
	}
}
