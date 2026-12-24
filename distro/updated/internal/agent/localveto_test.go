// SPDX-License-Identifier: MPL-2.0

package agent

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestLocalSessionVeto(t *testing.T) {
	const pcm = "asound/card0/pcm3p/sub0/status"
	cases := []struct {
		name  string
		files map[string]string
		want  string
	}{
		{"idle TV mode", map[string]string{pcm: "closed\n", "812/comm": "kinolune\n"}, ""},
		{"no sound card", map[string]string{"812/comm": "kinolune\n"}, ""},
		{"a film", map[string]string{pcm: "state: RUNNING\nowner_pid   : 900\n", "812/comm": "kinolune\n"}, "sound is playing"},
		{"a microphone only", map[string]string{"asound/card0/pcm0c/sub0/status": "state: RUNNING\n"}, ""},
		{"the desktop", map[string]string{pcm: "closed\n", "77/comm": "plasmashell\n"}, "the desktop is open"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			for name, text := range tc.files {
				p := filepath.Join(dir, name)
				if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(p, []byte(text), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			busy, reason, err := LocalSessionVeto{Proc: dir}.Busy(context.Background())
			if err != nil || busy != (tc.want != "") || reason != tc.want {
				t.Fatalf("busy=%v reason=%q err=%v, want %q", busy, reason, err, tc.want)
			}
		})
	}
}
