// SPDX-License-Identifier: MPL-2.0
#include "system_media.h"

#include <systemmediatransportcontrolsinterop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Storage.h>

#include <algorithm>
#include <chrono>
#include <thread>

namespace wf = winrt::Windows::Foundation;
namespace wm = winrt::Windows::Media;
namespace ws = winrt::Windows::Storage;

namespace {

bool StartsWith(const std::string& s, const char* prefix) {
  return s.rfind(prefix, 0) == 0;
}

// `C:/a/b.jpg` or `file:///C:/a%20b.jpg` as `C:\a\b.jpg`; empty when the
// artwork is not a local file.
std::wstring LocalPath(const std::string& uri) {
  std::wstring path;
  if (StartsWith(uri, "file:")) {
    const wf::Uri parsed(winrt::to_hstring(uri));
    path = wf::Uri::UnescapeComponent(parsed.Path()).c_str();
    if (!path.empty() && path.front() == L'/') {
      path.erase(0, 1);
    }
  } else if (uri.size() > 2 && uri[1] == ':') {
    path = winrt::to_hstring(uri).c_str();
  }
  std::replace(path.begin(), path.end(), L'/', L'\\');
  return path;
}

ws::Streams::RandomAccessStreamReference OpenArtwork(const std::string& uri) {
  if (StartsWith(uri, "http://") || StartsWith(uri, "https://")) {
    return ws::Streams::RandomAccessStreamReference::CreateFromUri(
        wf::Uri(winrt::to_hstring(uri)));
  }
  const std::wstring path = LocalPath(uri);
  if (path.empty()) {
    return nullptr;
  }
  return ws::Streams::RandomAccessStreamReference::CreateFromFile(
      ws::StorageFile::GetFileFromPathAsync(path).get());
}

}  // namespace

struct SystemMedia::Impl {
  HWND window;
  UINT message;
  wm::SystemMediaTransportControls controls{nullptr};
  winrt::event_token button_token{};
  winrt::event_token seek_token{};
  // What the panel shows: title, artwork… are sent only when they change.
  SystemMediaInfo shown;
  bool has_shown = false;

  void Post(Command command, int64_t position_ms = 0) const {
    ::PostMessageW(window, message, static_cast<WPARAM>(command),
                   static_cast<LPARAM>(position_ms));
  }

  void ShowItem(const SystemMediaInfo& info) {
    const auto updater = controls.DisplayUpdater();
    updater.ClearAll();
    if (info.kind == "music") {
      updater.Type(wm::MediaPlaybackType::Music);
      const auto p = updater.MusicProperties();
      p.Title(winrt::to_hstring(info.title));
      p.Artist(winrt::to_hstring(info.subtitle));
      p.AlbumTitle(winrt::to_hstring(info.album));
    } else {
      updater.Type(wm::MediaPlaybackType::Video);
      const auto p = updater.VideoProperties();
      p.Title(winrt::to_hstring(info.title));
      p.Subtitle(winrt::to_hstring(info.subtitle));
    }
    updater.Update();
    if (info.artwork_uri.empty()) {
      return;
    }
    // Opening a file waits for the disk: not on the window's thread. The
    // picture goes to the item that is still shown.
    std::thread([updater, uri = info.artwork_uri,
                 title = winrt::to_hstring(info.title),
                 music = info.kind == "music"] {
      try {
        winrt::init_apartment();
        const auto picture = OpenArtwork(uri);
        const auto now = music ? updater.MusicProperties().Title()
                               : updater.VideoProperties().Title();
        if (picture && now == title) {
          updater.Thumbnail(picture);
          updater.Update();
        }
      } catch (...) {
        // The panel stays without a picture.
      }
    }).detach();
  }

  void ShowTimeline(const SystemMediaInfo& info) {
    using std::chrono::milliseconds;
    const wm::SystemMediaTransportControlsTimelineProperties t;
    if (info.seekable) {
      const milliseconds end(info.duration_ms);
      t.EndTime(end);
      t.MaxSeekTime(end);
      t.Position(milliseconds(
          std::clamp<int64_t>(info.position_ms, 0, info.duration_ms)));
    }
    controls.UpdateTimelineProperties(t);
  }
};

SystemMedia::SystemMedia(HWND window, UINT message)
    : impl_(std::make_unique<Impl>()) {
  impl_->window = window;
  impl_->message = message;
  try {
    const auto interop =
        winrt::get_activation_factory<wm::SystemMediaTransportControls,
                                      ISystemMediaTransportControlsInterop>();
    winrt::check_hresult(interop->GetForWindow(
        window, winrt::guid_of<wm::SystemMediaTransportControls>(),
        winrt::put_abi(impl_->controls)));
    impl_->controls.IsEnabled(false);
    const Impl* impl = impl_.get();
    impl_->button_token = impl_->controls.ButtonPressed(
        [impl](const auto&, const auto& args) {
          switch (args.Button()) {
            case wm::SystemMediaTransportControlsButton::Play:
              impl->Post(Command::kPlay);
              break;
            case wm::SystemMediaTransportControlsButton::Pause:
              impl->Post(Command::kPause);
              break;
            case wm::SystemMediaTransportControlsButton::Next:
              impl->Post(Command::kNext);
              break;
            case wm::SystemMediaTransportControlsButton::Previous:
              impl->Post(Command::kPrevious);
              break;
            case wm::SystemMediaTransportControlsButton::Stop:
              impl->Post(Command::kStop);
              break;
            default:
              break;
          }
        });
    impl_->seek_token = impl_->controls.PlaybackPositionChangeRequested(
        [impl](const auto&, const auto& args) {
          impl->Post(Command::kSeek,
                     std::chrono::duration_cast<std::chrono::milliseconds>(
                         args.RequestedPlaybackPosition())
                         .count());
        });
  } catch (...) {
    // No media panel (Windows N without the media pack): the app works on.
    impl_->controls = nullptr;
  }
}

SystemMedia::~SystemMedia() {
  if (!impl_->controls) {
    return;
  }
  try {
    impl_->controls.ButtonPressed(impl_->button_token);
    impl_->controls.PlaybackPositionChangeRequested(impl_->seek_token);
    impl_->controls.IsEnabled(false);
  } catch (...) {
  }
}

void SystemMedia::Update(const SystemMediaInfo& info) {
  if (!impl_->controls) {
    return;
  }
  try {
    const auto& c = impl_->controls;
    c.IsPlayEnabled(true);
    c.IsPauseEnabled(true);
    c.IsStopEnabled(true);
    c.IsNextEnabled(info.has_next);
    c.IsPreviousEnabled(info.has_previous);
    c.PlaybackRate(info.rate);
    c.PlaybackStatus(info.ended     ? wm::MediaPlaybackStatus::Stopped
                     : info.playing ? wm::MediaPlaybackStatus::Playing
                                    : wm::MediaPlaybackStatus::Paused);
    c.IsEnabled(true);
    const SystemMediaInfo& s = impl_->shown;
    if (!impl_->has_shown || s.kind != info.kind || s.id != info.id ||
        s.title != info.title || s.subtitle != info.subtitle ||
        s.album != info.album || s.artwork_uri != info.artwork_uri) {
      impl_->ShowItem(info);
    }
    impl_->shown = info;
    impl_->has_shown = true;
    impl_->ShowTimeline(info);
  } catch (...) {
    // A panel that fails must not touch playback.
  }
}

void SystemMedia::Clear() {
  if (!impl_->controls) {
    return;
  }
  impl_->has_shown = false;
  try {
    impl_->controls.DisplayUpdater().ClearAll();
    impl_->controls.DisplayUpdater().Update();
    impl_->controls.PlaybackStatus(wm::MediaPlaybackStatus::Closed);
    impl_->controls.IsEnabled(false);
  } catch (...) {
  }
}

const char* SystemMedia::Name(Command command) {
  switch (command) {
    case Command::kPlay:
      return "play";
    case Command::kPause:
      return "pause";
    case Command::kNext:
      return "next";
    case Command::kPrevious:
      return "previous";
    case Command::kStop:
      return "stop";
    case Command::kSeek:
      return "seek";
  }
  return "";
}
