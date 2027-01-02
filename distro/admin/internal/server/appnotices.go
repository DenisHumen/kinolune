// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"reflect"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

// noticesEvery: new notices reach the media server this soon. Every
// peopleEvery they go again: it may have restarted and forgotten them.
const noticesEvery = 30 * time.Second

// KeepNotices brings the notices to the media server, where the app at home
// finds them (DIST-073), until ctx ends.
func (s *Server) KeepNotices(ctx context.Context) {
	if s.Media == nil || s.Notices == nil {
		return
	}
	t := time.NewTicker(noticesEvery)
	defer t.Stop()
	var told []notify.Notice
	var at time.Time
	for {
		list, err := s.Notices.List()
		if err != nil {
			s.log().Warn("notices for the app", "err", err)
		} else if at.IsZero() || time.Since(at) >= peopleEvery || !reflect.DeepEqual(list, told) {
			once, cancel := context.WithTimeout(ctx, noticesEvery)
			if err := s.tellNotices(once, list); err != nil {
				s.log().Debug("media server: notices", "err", err)
			} else {
				told, at = list, time.Now()
			}
			cancel()
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

func (s *Server) tellNotices(ctx context.Context, list []notify.Notice) error {
	// The wishes of the person; without them everything is told.
	var wishes notify.Settings
	if s.Backups != nil && len(list) > 0 {
		resp, err := s.Backups.Do(ctx, privhelper.Request{Op: privhelper.OpNotify})
		if err != nil {
			s.log().Warn("notices for the app: settings", "err", err)
		} else if resp.Notify != nil {
			wishes = resp.Notify.Settings
		}
	}
	return s.Media.SetNotices(ctx, wishes.App(list, time.Now()))
}
