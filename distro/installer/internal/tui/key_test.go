// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"io"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
)

const testKey = "cbdefghi-jklnrtuv-cbdefghi-jklnrtuv-cbdefghi-jklnrtuv-cbdefghi-vutrnlkj"

func TestEncryptedDisk(t *testing.T) {
	h := newHarness(t, "01-live-usb-nas", Options{})
	h.m.tpm = true
	h.env.installFn = func(_ *answers.Answers, log io.Writer) (string, error) {
		log.(KeySink).RecoveryKey(testKey)
		return "$y$j9T$x$y", nil
	}
	h.keys("enter", "enter")
	h.want(scrLayout)
	h.keys("down", "down", "down", "space")
	h.golden("uk-03-layout-encrypted")
	h.keys("enter", "enter", "down", "down", "=password1", "down", "=password1", "enter", "enter", "enter")
	h.want(scrSummary)
	h.golden("uk-07-summary-encrypted")
	h.keys("=nvme0n1", "enter")
	h.want(scrKey)
	if !h.env.installed[0].Disk.Encrypt {
		t.Error("encrypt is not in the answers")
	}
	h.golden("uk-09-key")
	// On the computer's own screen the code is bigger, or there is none.
	h.m.opt.Console = true
	h.golden("console-uk-09-key-small")
	h.send(tea.WindowSizeMsg{Width: 160, Height: 50})
	h.golden("console-uk-09-key")
	h.m.opt.Console = false
	h.send(tea.WindowSizeMsg{Width: 80, Height: 24})
	// Nobody goes past the key without its end.
	for _, wrong := range []string{"", "cbdefghi"} {
		h.keys("ctrl+u")
		if wrong != "" {
			h.keys("=" + wrong)
		}
		h.keys("enter")
		h.want(scrKey)
		if h.m.msg == "" {
			t.Errorf("no message after %q", wrong)
		}
	}
	h.keys("ctrl+u", "=VUTRNLKJ", "enter")
	h.want(scrDone)
	if strings.Contains(h.m.View(), testKey) {
		t.Error("the key is still on the screen")
	}
}

func TestQRLines(t *testing.T) {
	l := QRLines(testKey)
	if len(l) == 0 || len(l) > 20 {
		t.Fatalf("%d lines", len(l))
	}
	for _, x := range l {
		if len([]rune(x)) != len([]rune(l[0])) {
			t.Fatal("lines of different width")
		}
	}
}
