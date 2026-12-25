// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#ifndef VIDEO_OUTPUT_H_
#define VIDEO_OUTPUT_H_

#include <atomic>
#include <deque>
#include <optional>

#include <client.h>
#include <render.h>
#include <render_gl.h>

#include <future>
#include <memory>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include "angle_surface_manager.h"
#include "thread_pool.h"

typedef struct _VideoOutputConfiguration {
  std::optional<int64_t> width;
  std::optional<int64_t> height;
  bool enable_hardware_acceleration;

  _VideoOutputConfiguration(std::optional<int64_t> width = std::nullopt,
                            std::optional<int64_t> height = std::nullopt,
                            bool enable_hardware_acceleration = true)
      : width(width),
        height(height),
        enable_hardware_acceleration(enable_hardware_acceleration) {}
} VideoOutputConfiguration;

// Kinolune (BUG-351): one texture registered with Flutter & everything the
// engine reads through it. Flutter's raster thread asks for the picture at any
// moment, also while |VideoOutput| already has a texture of another size, so a
// texture never looks into the state of |VideoOutput| that changes with it.
struct VideoOutputTexture {
  // The order of creation. |id| is an address inside the engine: not ordered.
  int64_t serial = 0;
  int64_t id = 0;
  int64_t width = 0;
  int64_t height = 0;
  std::unique_ptr<flutter::TextureVariant> variant = nullptr;
  // False after a newer texture has taken its place: it keeps its last picture.
  std::atomic<bool> current = true;
  // The engine has asked for the picture at least once.
  std::atomic<bool> shown = false;

  // H/W rendering. |d3d_texture| keeps the handle in |surface| valid.
  FlutterDesktopGpuSurfaceDescriptor surface = {};
  Microsoft::WRL::ComPtr<ID3D11Texture2D> d3d_texture = nullptr;

  // S/W rendering.
  FlutterDesktopPixelBuffer pixels = {};
  std::unique_ptr<uint8_t[]> buffer = nullptr;
};

class VideoOutput {
 public:
  VideoOutput(int64_t handle,
              VideoOutputConfiguration configuration,
              flutter::PluginRegistrarWindows* registrar,
              ThreadPool* thread_pool_ref);

  ~VideoOutput();

  void SetTextureUpdateCallback(
      std::function<void(int64_t, int64_t, int64_t)> callback);

  void SetSize(std::optional<int64_t> width, std::optional<int64_t> height);

 private:
  void NotifyRender();

  void Render();

  void CheckAndResize();

  // Replaces |current_| by a texture of another size. The replaced one stays
  // registered with its last picture until the new one is on the screen, see
  // |DropTexturesBefore|.
  void Resize(int64_t required_width, int64_t required_height);

  // Called by the engine, on its raster thread, whenever it draws |texture|.
  void OnTextureShown(VideoOutputTexture* texture);

  // Unregisters the textures created before the given one.
  void DropTexturesBefore(int64_t serial);

  // The engine lets go of |texture| on its raster thread, |on_gone| runs there.
  void Unregister(std::shared_ptr<VideoOutputTexture> texture,
                  std::function<void()> on_gone = nullptr);

  int64_t GetVideoWidth();

  int64_t GetVideoHeight();

  std::optional<int64_t> height_ = std::nullopt;
  std::optional<int64_t> width_ = std::nullopt;
  VideoOutputConfiguration configuration_ = VideoOutputConfiguration{};

  mpv_handle* handle_ = nullptr;
  mpv_render_context* render_context_ = nullptr;
  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  ThreadPool* thread_pool_ref_ = nullptr;
  // Set first in the destructor: tasks still in the thread pool do nothing.
  std::atomic<bool> destroyed_ = false;

  // All the textures still registered, the oldest first. Like everything below,
  // used only on the thread pool & by the destructor once the pool is done.
  std::deque<std::shared_ptr<VideoOutputTexture>> textures_ = {};
  // The one frames are drawn into; the last of |textures_|, or none.
  std::shared_ptr<VideoOutputTexture> current_ = nullptr;
  int64_t next_serial_ = 0;
  // |current_| is new: Dart gets its ID after its first picture is drawn.
  bool announce_ = false;

  // H/W rendering. |nullptr| means S/W rendering.
  std::unique_ptr<ANGLESurfaceManager> surface_manager_ = nullptr;

  // Public notifier. This is called when a new texture is registered & texture
  // ID is changed. Only happens when video output resolution changes.
  std::function<void(int64_t, int64_t, int64_t)> texture_update_callback_ =
      [](int64_t, int64_t, int64_t) {};
};

#endif  // VIDEO_OUTPUT_H_
