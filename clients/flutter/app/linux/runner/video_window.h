// SPDX-License-Identifier: MPL-2.0
#ifndef VIDEO_WINDOW_H_
#define VIDEO_WINDOW_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// PLAY-DSK-003 on the channel `app.kinolune/video_window` (pa_player,
// hdr_window.dart): HDR films and Dolby Vision profile 5. Flutter draws in
// 8-bit SDR, so libmpv draws into a Wayland surface under the window, and the
// window lets it through where Flutter leaves its pixels transparent. Under
// X11 every film stays in the texture.
//
// - `hdr`: the desktop shows this window on a monitor that goes brighter than
//   the white of the interface (color-management-v1);
// - `open`: what libmpv takes as `--wid` with gpu-context=waylandembed, 0 when
//   there is no Wayland or no Vulkan; `close` takes the surface away;
// - `place`: where the picture is, in pixels of the Flutter view;
// - `changed` goes to Dart when the answer to `hdr` is another one.
void video_window_register(FlView* view, GtkWindow* window);

#endif  // VIDEO_WINDOW_H_
