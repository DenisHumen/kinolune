// SPDX-License-Identifier: MPL-2.0
//
// PLAY-DSK-006: the Windows media panel (volume flyout, lock screen) and the
// media keys, through SystemMediaTransportControls. The plain interface keeps
// C++/WinRT, which needs C++ exceptions, out of the rest of the runner.

#ifndef RUNNER_SYSTEM_MEDIA_H_
#define RUNNER_SYSTEM_MEDIA_H_

#include <windows.h>

#include <cstdint>
#include <memory>
#include <string>

struct SystemMediaInfo {
  std::string kind;  // music, video, live
  std::string id;
  std::string title;
  std::string subtitle;
  std::string album;
  std::string artwork_uri;
  int64_t duration_ms = 0;
  int64_t position_ms = 0;
  double rate = 1.0;
  bool playing = false;
  bool buffering = false;
  bool ended = false;
  bool has_next = false;
  bool has_previous = false;
  bool seekable = false;
};

class SystemMedia {
 public:
  // The commands of `MediaSessionCommand` (media_session.dart) Windows sends.
  enum class Command { kPlay = 1, kPause, kNext, kPrevious, kStop, kSeek };

  // Commands come on a system thread and are posted to |window| as |message|:
  // wparam is the Command, lparam the position of a seek in milliseconds.
  SystemMedia(HWND window, UINT message);
  ~SystemMedia();
  SystemMedia(const SystemMedia&) = delete;
  SystemMedia& operator=(const SystemMedia&) = delete;

  void Update(const SystemMediaInfo& info);
  void Clear();

  // The name of |command| on the Dart side.
  static const char* Name(Command command);

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

#endif  // RUNNER_SYSTEM_MEDIA_H_
