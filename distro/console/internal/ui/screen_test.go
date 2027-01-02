// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/charmbracelet/lipgloss"
	"github.com/muesli/termenv"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/fake"
	"github.com/DenisHumen/kinolune/distro/console/kit/kittest"
	"github.com/DenisHumen/kinolune/distro/i18n"
)

// notInFont are characters the screens must not have: only what the console
// font (Terminus) draws may be used.
const notInFont = "✓✗⚠•›❯⟳▉▊▋▍▎▏"

// screens are the golden screens: how to get there.
var screens = []struct {
	name string
	big  bool // also at 200x60
	go_  func(a *app)
}{
	{"overview", true, func(a *app) { a.keys("1") }},
	{"storage", true, func(a *app) { a.open(secStorage) }},
	{"pool", false, func(a *app) { a.open(secStorage); a.press1("pool:media") }},
	{"pool-not-mounted", false, func(a *app) { notMounted(a); a.press1("pool:media") }},
	{"storage-not-mounted", false, notMounted},
	{"overview-one-disk", false, func(a *app) { oneDisk(a); a.open(secOverview) }},
	{"storage-one-disk", false, func(a *app) { oneDisk(a); a.open(secStorage) }},
	{"drive", false, func(a *app) { a.open(secStorage); a.press1("disk:WDC-WD-C5678") }},
	{"wizard1", false, func(a *app) { a.open(secStorage); a.press1("create"); a.keys("space", "down") }},
	{"wizard2", false, func(a *app) { wizard2(a) }},
	{"wizard3", false, func(a *app) { wizard3(a) }},
	{"creating", false, func(a *app) {
		wizard3(a)
		a.typed("name", "archive")
		a.typed("disks", "sdc sdd")
		a.typed("password", fake.Password)
		a.choose("go")
		a.send(kittest.Key(a.t, "enter"))
	}},
	{"replace", false, func(a *app) {
		a.open(secStorage)
		a.press1("pool:media")
		a.press1("replace")
		a.choose("WDC-WD-D9012")
		a.keys("space")
	}},
	{"shares", false, func(a *app) { a.open(secShares) }},
	{"services", false, func(a *app) { a.open(secServices) }},
	{"service", false, func(a *app) { a.open(secServices); a.press1("smb.service") }},
	{"network", false, func(a *app) { a.open(secNetwork) }},
	{"connection", false, func(a *app) {
		a.open(secNetwork)
		a.press1("net:5b1c3c1e-8f3e-4c39-9c8d-1f2a3b4c5d6e")
	}},
	{"ssh", false, func(a *app) { a.open(secNetwork); a.press1("ssh") }},
	{"updates", true, func(a *app) { a.open(secUpdates) }},
	{"apply", false, func(a *app) { a.open(secUpdates); a.press1("apply") }},
	{"rollback", false, func(a *app) { a.open(secUpdates); a.press1("rollback") }},
	{"update-settings", false, func(a *app) { a.open(secUpdates); a.press1("settings") }},
	{"users", false, func(a *app) { a.open(secUsers) }},
	{"user", false, func(a *app) { a.open(secUsers); a.press1("user:boris") }},
	{"user-add", false, func(a *app) { a.open(secUsers); a.press1("add") }},
	{"user-delete", false, func(a *app) { a.open(secUsers); a.press1("user:boris"); a.press1("delete") }},
	{"journal", true, func(a *app) { a.open(secJournal); a.press1("alpha-media.service") }},
	{"power", false, func(a *app) { a.open(secPower) }},
	{"poweroff", false, func(a *app) { a.open(secPower); a.press1("poweroff") }},
	{"shell", false, func(a *app) { a.open(secShell) }},
	{"address", false, func(a *app) { addressForm(a) }},
	{"address-confirm", false, func(a *app) { addressForm(a); a.press1("next") }},
	{"address-waiting", false, func(a *app) { addressWaits(a, "waiting", true) }},
	{"address-silent", false, func(a *app) {
		setChecks(a, "waiting", true, "silent", "silent")
		a.open(secNetwork)
		a.keys("f5")
		a.run(a.push(a.changePage()))
	}},
	{"address-kept", false, func(a *app) { addressWaits(a, "kept", false) }},
	{"address-returned", false, func(a *app) { addressWaits(a, "returned", false) }},
	{"help", false, func(a *app) { a.keys("f1") }},
	{"quit", false, func(a *app) { a.keys("ctrl+c") }},
}

// notMounted is a pool that did not come up after a restart.
func notMounted(a *app) {
	a.api.Edit("storage", func(d map[string]any) {
		p := d["pools"].([]any)[0].(map[string]any)
		p["mounted"], p["health"], p["size"], p["free"] = false, nil, 0, 0
	})
	a.open(secStorage)
	a.keys("f5")
}

// oneDisk is a mini PC: the system and the storage are on its only disk.
func oneDisk(a *app) {
	dev := ""
	a.api.Edit("disks", func(d map[string]any) {
		for _, x := range d["drives"].([]any) {
			if x := x.(map[string]any); x["system"] == true {
				dev = x["devices"].([]any)[0].(string) + "p4"
				x["devices"] = append(x["devices"].([]any), dev)
				d["drives"] = []any{x}
				return
			}
		}
		a.t.Fatal("no system disk")
	})
	a.api.Edit("storage", func(s map[string]any) {
		p := s["pools"].([]any)[0].(map[string]any)
		p["layout"] = "btrfs single/dup"
		p["health"] = map[string]any{"state": "ok", "rebuild": -1, "members": []any{map[string]any{"device": dev, "devid": 1, "state": "ok"}}}
		s["pools"], s["disks"] = []any{p}, []any{}
	})
	a.open(secStorage)
	a.keys("f5")
}

func wizard2(a *app) {
	a.open(secStorage)
	a.press1("create")
	for _, id := range []string{"WDC-WD-C5678", "WDC-WD-D9012"} {
		a.choose(id)
		a.keys("space")
	}
	a.api.On("POST /storage/plan", func(r fake.Request) *fake.Answer {
		plan := map[string]any{"goal": r.Body["goal"], "capacity": 4e12, "tolerates": 1}
		layout := "btrfs raid1/raid1"
		switch r.Body["goal"] {
		case "max_space":
			plan["capacity"], plan["tolerates"], layout = 8e12, 0, "btrfs single/raid1"
		case "safe":
			return fake.Error(400, "bad_request")
		}
		return &fake.Answer{Status: 200, Body: map[string]any{"plan": plan, "layout": layout}}
	})
	a.press1("next")
}

func wizard3(a *app) { wizard2(a); a.press1("next") }

func TestGolden(t *testing.T) {
	for _, lang := range i18n.Langs {
		for _, s := range screens {
			sizes := []kittest.Screen{{W: 80, H: 24, Forbidden: notInFont}}
			if s.big {
				sizes = append(sizes, kittest.Screen{W: 200, H: 60, Forbidden: notInFont})
			}
			for _, size := range sizes {
				name := fmt.Sprintf("%s-%dx%d-%s", lang, size.W, size.H, s.name)
				t.Run(name, func(t *testing.T) {
					a := home(t, fake.New(t).Home(), func(o *Options) { o.Lang = lang })
					a.send(tea.WindowSizeMsg{Width: size.W, Height: size.H})
					s.go_(a)
					kittest.Golden(t, golden(name), a.View(), size)
					check(t, a)
				})
			}
		}
	}
}

func golden(name string) string {
	return filepath.Join("..", "..", "testdata", "golden", name+".txt")
}

// Before the log-in, and without the server.
func TestGoldenOutside(t *testing.T) {
	size := kittest.Screen{W: 80, H: 24, Forbidden: notInFont}
	for _, lang := range i18n.Langs {
		for _, kiosk := range []bool{false, true} {
			name := lang + "-80x24-login"
			if kiosk {
				name += "-tty1"
			}
			a := start(t, fake.New(t).Home(), func(o *Options) { o.Lang, o.Kiosk, o.User = lang, kiosk, "" })
			kittest.Golden(t, golden(name), a.View(), size)
			check(t, a)
			a.api.Down(true)
			a.run(a.reach())
			if !kiosk {
				kittest.Golden(t, golden(lang+"-80x24-down"), a.View(), size)
			}
		}
	}
	a := start(t, fake.New(t).Home())
	a.send(tea.WindowSizeMsg{Width: 200, Height: 60})
	kittest.Golden(t, golden("ru-200x60-login"), a.View(), kittest.Screen{W: 200, H: 60, Forbidden: notInFont})
}

// cutLabel is a name of facts that did not fit its column.
var cutLabel = regexp.MustCompile(`^.{25}…  `)

// check is what every screen must satisfy whatever it shows.
func check(t *testing.T, a *app) {
	t.Helper()
	lipgloss.SetColorProfile(termenv.ANSI)
	defer lipgloss.SetColorProfile(termenv.Ascii)
	v := a.View()
	marks := 0
	for _, l := range strings.Split(ansi.ReplaceAllString(v, ""), "\n") {
		if strings.HasPrefix(l, "> ") || strings.Contains(l, "│ > ") || strings.HasPrefix(strings.TrimLeft(l, " "), "> ") {
			marks++
		}
	}
	if want := 1; marks != want && !a.help && !strings.Contains(flat(v), "↑↓ ") || marks > 1 {
		t.Errorf("%d rows are marked:\n%s", marks, v)
	}
	for _, r := range a.page().rows() {
		if cutLabel.MatchString(r.text) {
			t.Errorf("a label is cut: %q", r.text)
		}
	}
	if a.login == nil && !a.help {
		if keys := a.keysOf(a.page()); width(keys) > minW {
			t.Errorf("the line of keys is %d cells wide: %q", width(keys), keys)
		}
	}
}

// The colours are part of the design: signs, the inverted focus, bold titles.
func TestColours(t *testing.T) {
	lipgloss.SetColorProfile(termenv.ANSI)
	defer lipgloss.SetColorProfile(termenv.Ascii)
	for _, s := range screens {
		if !s.big {
			continue
		}
		a := home(t, fake.New(t).Home())
		s.go_(a)
		kittest.Compare(t, golden("ru-ansi-"+s.name), strings.ReplaceAll(a.View(), "\x1b", "␛")+"\n")
	}
}

// Without UTF-8 every screen is plain ASCII, in English.
func TestASCII(t *testing.T) {
	for _, s := range screens {
		a := home(t, fake.New(t).Home(), func(o *Options) { o.ASCII = true })
		s.go_(a)
		v := ansi.ReplaceAllString(a.View(), "")
		for _, r := range v {
			if r > 126 {
				t.Errorf("%s: %q in\n%s", s.name, r, v)
				break
			}
		}
		if s.name == "overview" || s.name == "storage" {
			kittest.Golden(t, golden("ascii-80x24-"+s.name), v, kittest.Screen{W: 80, H: 24})
		}
	}
	a := home(t, fake.New(t).Home(), func(o *Options) { o.ASCII = true })
	a.keys("f2")
	a.has("English only")
}

func TestSizes(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.send(tea.WindowSizeMsg{})
	if a.w != 80 || a.h != 24 {
		t.Error("a serial port without a size is not 80x24:", a.w, a.h)
	}
	a.send(tea.WindowSizeMsg{Width: 60, Height: 20})
	if v := a.View(); !strings.Contains(flat(v), "Нужно окно не меньше 80×24. Сейчас 60×20.") {
		t.Error(v)
	}
	for _, w := range []int{80, 81, 100, 132, 200} {
		for _, h := range []int{24, 25, 43, 60} {
			a.send(tea.WindowSizeMsg{Width: w, Height: h})
			lines := strings.Split(a.View(), "\n")
			if len(lines) != h {
				t.Errorf("%dx%d: %d lines", w, h, len(lines))
			}
			for _, l := range lines {
				if width(l) > w {
					t.Errorf("%dx%d: %q", w, h, l)
				}
			}
		}
	}
}

func TestFocusStaysInSight(t *testing.T) {
	a := home(t, fake.New(t).Home())
	a.api.Edit("disks", func(d map[string]any) {
		l := d["drives"].([]any)
		for i := range 40 {
			x := map[string]any{}
			for k, v := range l[3].(map[string]any) {
				x[k] = v
			}
			x["id"], x["devices"] = fmt.Sprint("d", i), []any{fmt.Sprintf("/dev/sdz%d", i)}
			l = append(l, x)
		}
		d["drives"] = l
	})
	a.open(secStorage)
	a.keys("f5")
	seen := map[string]bool{}
	for range 60 {
		v := a.View()
		if n := strings.Count(v, "│ > "); n != 1 {
			t.Fatalf("%d marks:\n%s", n, v)
		}
		seen[a.page().focus] = true
		a.keys("down")
	}
	if !seen["disk:d39"] || !seen["create"] {
		t.Error("the end is out of reach")
	}
	a.keys("home")
	if a.page().focus != "pool:media" {
		t.Error("home", a.page().focus)
	}
}

var plural = regexp.MustCompile(`\.(one|few|many|other)$`)

var tuiKey = regexp.MustCompile(`"((?:tui|common|err|login|svc|upd|net|fw|users|share|ssh|disk|pool|notice|node|power|dur|unit|tree|tab|task|sys)\.[a-zA-Z0-9_.-]*[a-z0-9])"`)

// Every text of the source exists, and every tui.* text is used: a phrase
// nobody reads is a phrase nobody checks.
func TestTexts(t *testing.T) {
	used := map[string]bool{}
	for _, dir := range []string{".", "../plain", "../../cmd/kinolune-console", "../../cmd/screen-texts"} {
		files, _ := filepath.Glob(filepath.Join(dir, "*.go"))
		for _, f := range files {
			if strings.HasSuffix(f, "_test.go") {
				continue
			}
			b, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			for _, m := range tuiKey.FindAllStringSubmatch(string(b), -1) {
				used[m[1]] = true
			}
		}
	}
	for _, k := range []string{"move", "enter", "back", "tab", "space", "sections", "help", "lang", "shell", "refresh", "journal", "quit", "mouse", "size"} {
		used["tui.h."+k] = true
	}
	for _, lang := range i18n.Langs {
		d, _ := i18n.Load(lang)
		for k := range used {
			if !d.Has(k) && !d.Has(k+".other") {
				t.Errorf("%s: no text %s", lang, k)
			}
		}
		d.Keys(func(k, _ string) {
			base := plural.ReplaceAllString(k, "")
			if strings.HasPrefix(k, "tui.") && !used[k] && !used[base] {
				t.Errorf("%s: %s is not used", lang, k)
			}
		})
		for _, k := range sectionNames {
			if w := width(d.T(k)); w > 16 {
				t.Errorf("%s: %s is %d cells wide, the menu has 16", lang, k, w)
			}
		}
	}
}
