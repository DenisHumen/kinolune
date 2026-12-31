// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"context"
	"slices"
	"testing"
)

// A pool goes and comes back: other sources are copied on, a backup that has
// nothing else rests, and one that was off stays off.
func TestForgetPool(t *testing.T) {
	m := &Manager{Dir: t.TempDir(), RunDir: t.TempDir()}
	want := map[string]Target{}
	for id, x := range map[string]Target{
		"aaaaaaaaaa": {Spec: Spec{Sources: []string{SourceUsers, "films/media", "tank/photos"}, Enabled: true}},
		"bbbbbbbbbb": {Spec: Spec{Sources: []string{"films/media"}, Enabled: true}},
		"cccccccccc": {Spec: Spec{Sources: []string{"films/media"}}},
		"dddddddddd": {Spec: Spec{Sources: []string{"filmstwo/media"}, Enabled: true}},
	} {
		x.ID, x.Spec.Name, x.Kind, x.Disk, x.Folder, x.Every, x.At = id, "USB", KindUSB, "1111-2222", "nas", "daily", "03:00"
		if err := x.Check(); err != nil {
			t.Fatal(err)
		}
		if err := m.saveTarget(x); err != nil {
			t.Fatal(err)
		}
		want[id] = x
	}
	gone, err := m.ForgetPool(context.Background(), "films")
	if err != nil || len(gone) != 2 {
		t.Fatalf("%v %v", gone, err)
	}
	if a, _ := m.Target("aaaaaaaaaa"); !a.Enabled || slices.Contains(a.Sources, "films/media") || len(a.Sources) != 2 {
		t.Errorf("a: %+v", a)
	}
	if b, _ := m.Target("bbbbbbbbbb"); b.Enabled {
		t.Errorf("b: %+v", b)
	}
	m.RememberPool("films", gone)
	for id, w := range want {
		got, err := m.Target(id)
		slices.Sort(got.Sources)
		slices.Sort(w.Sources)
		if err != nil || got.Enabled != w.Enabled || !slices.Equal(got.Sources, w.Sources) {
			t.Errorf("%s: %+v %v", id, got, err)
		}
	}
}
