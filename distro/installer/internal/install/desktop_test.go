// SPDX-License-Identifier: MPL-2.0

package install

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
)

const desktopAnswers = `{"version":1,"edition":"desktop","disk":{"path":"/dev/nvme0n1"},
	"user":{"name":"olena","password":"correct horse"},"start":"desktop","keyboard":"us,ua","timezone":"Europe/Kyiv","language":"uk"}`

const desktopPayload = "ALPHA_IMAGE_REPO=ghcr.io/denishumen/alpha-os-desktop\nALPHA_SIGNATURE_POLICY=enforce\n"

func desktopSetup(t *testing.T) setup {
	t.Helper()
	// newSetup loads answers for Server.
	s := newSetup(t, "04-qemu-ci", qemuAnswers)
	a, err := answers.LoadFor(strings.NewReader(desktopAnswers), answers.EditionDesktop)
	if err != nil {
		t.Fatal(err)
	}
	s.in.Answers = a
	s.fake.payload = desktopPayload
	return s
}

func TestDesktopInstall(t *testing.T) {
	s := desktopSetup(t)
	if err := s.in.Run(context.Background()); err != nil {
		t.Fatalf("%v\n%s", err, s.log)
	}
	sr := filepath.Join(s.fake.root, "ostree", "deploy", "default")
	dep := filepath.Join(sr, "deploy", "0123abcd.0")
	read := func(p string) string {
		t.Helper()
		b, err := os.ReadFile(p)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	group := read(filepath.Join(dep, "etc", "group"))
	for _, want := range []string{"wheel:x:10:olena\n", "kinolune:x:999:olena\n"} {
		if !strings.Contains(group, want) {
			t.Errorf("no %q in\n%s", want, group)
		}
	}
	if g := read(filepath.Join(dep, "etc", "gshadow")); !strings.Contains(g, "kinolune:::olena\n") || !strings.Contains(g, "wheel:::olena\n") {
		t.Errorf("gshadow:\n%s", g)
	}
	if got := read(filepath.Join(dep, "etc", "locale.conf")); got != "LANG=uk_UA.UTF-8\n" {
		t.Errorf("locale.conf %q", got)
	}
	if got, err := os.Readlink(filepath.Join(dep, "etc", "localtime")); err != nil || got != "../usr/share/zoneinfo/Europe/Kyiv" {
		t.Errorf("localtime %q %v", got, err)
	}
	if got := read(filepath.Join(dep, "etc", "hostname")); got != "kinolune-tv\n" {
		t.Errorf("hostname %q", got)
	}
	// BUG-934: without it the file manager shows a full device with no name.
	if got := read(filepath.Join(dep, "etc", "fstab")); !strings.Contains(got, "\ncomposefs / overlay ro,x-gvfs-hide 0 0\n") {
		t.Errorf("/ is not hidden from the file manager:\n%s", got)
	}
	varSub := filepath.Join(s.fake.root, VarSubvolume)
	home := filepath.Join(varSub, "home", "olena")
	if got := read(filepath.Join(home, startFile)); got != "desktop\n" {
		t.Errorf("start %q", got)
	}
	if got := read(filepath.Join(home, ".config", "kxkbrc")); !strings.Contains(got, "\nLayoutList=us,ua\n") || !strings.Contains(got, "\nUse=true\n") {
		t.Errorf("kxkbrc:\n%s", got)
	}
	// Everything in the home belongs to the user, the new folders too.
	for _, p := range []string{".local", ".local/state", ".local/state/kinolune-session", startFile, ".config", ".config/kxkbrc"} {
		found := false
		for own, uid := range s.own {
			found = found || strings.HasSuffix(own, "home/olena/"+p) && uid >= 1000
		}
		if !found {
			t.Errorf("%s is not given to the user: %v", p, s.own)
		}
	}
	if _, err := os.Stat(filepath.Join(varSub, strings.TrimPrefix(SambaImportPath, "/var"))); !os.IsNotExist(err) {
		t.Errorf("a Samba password on Desktop: %v", err)
	}
	if info := read(filepath.Join(varSub, "lib", "alpha", "install.json")); !strings.Contains(info, `"edition": "desktop"`) ||
		!strings.Contains(info, `"target": "ghcr.io/denishumen/alpha-os-desktop:stable"`) || !strings.Contains(info, `"data_pool": null`) {
		t.Errorf("install.json:\n%s", info)
	}
	if len(s.in.Layout.Parts) != 3 {
		t.Errorf("layout %+v", s.in.Layout.Parts)
	}
	var plan strings.Builder
	if err := s.in.WritePlan(&plan); err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"Kinolune OS Desktop installation plan", "olena (wheel, kinolune)", "Keyboard: us,ua", "Start:    desktop"} {
		if !strings.Contains(plan.String(), want) {
			t.Errorf("no %q in the plan:\n%s", want, &plan)
		}
	}
}

// The wrong image on the medium is found before the disk is touched.
func TestPayloadOfAnotherEdition(t *testing.T) {
	desktop := desktopSetup(t)
	desktop.fake.payload = "" // the Server image
	server := newSetup(t, "04-qemu-ci", qemuAnswers)
	server.fake.payload = desktopPayload
	// The signature policy given in the answer file does not turn this off.
	given := newSetup(t, "04-qemu-ci", qemuAnswers)
	given.fake.payload = desktopPayload
	off := false
	given.in.Answers.Image.EnforceSignaturePolicy = &off
	for name, s := range map[string]setup{"desktop": desktop, "server": server, "policy given": given} {
		err := s.in.Run(context.Background())
		if err == nil || !strings.Contains(err.Error(), "the image on this medium is the edition") {
			t.Errorf("%s: %v", name, err)
		}
		if len(s.fake.cmds) != 1 {
			t.Errorf("%s: %d commands before the refusal", name, len(s.fake.cmds))
		}
	}
}

func TestEnsureGroup(t *testing.T) {
	dir := t.TempDir()
	etc, lib := filepath.Join(dir, "etc"), filepath.Join(dir, "lib")
	_ = os.WriteFile(etc, []byte("root:x:0:\n"), 0o644)
	_ = os.WriteFile(lib, []byte("kinolune:x:970:\n"), 0o644)
	if err := ensureGroup(etc, lib, "kinolune", nil); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(etc); string(b) != "root:x:0:\n" {
		t.Errorf("the group of the image is repeated: %q", b)
	}
	if err := ensureGroup(etc, filepath.Join(dir, "none"), "kinolune", map[int]bool{999: true, 998: true}); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(etc); string(b) != "root:x:0:\nkinolune:x:997:\n" {
		t.Errorf("%q", b)
	}
}
