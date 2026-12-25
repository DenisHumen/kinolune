// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "video_output.h"

#include <algorithm>

// Limit the frame size to 1080p in software rendering.
// This is for performance reasons & to avoid allocating too much memory.
#define SW_RENDERING_MAX_WIDTH 1920
#define SW_RENDERING_MAX_HEIGHT 1080

// More textures than this wait for the engine only when it draws much slower
// than the size of the video changes.
static constexpr size_t kMaxTextures = 8;

VideoOutput::VideoOutput(int64_t handle,
                         VideoOutputConfiguration configuration,
                         flutter::PluginRegistrarWindows* registrar,
                         ThreadPool* thread_pool_ref)
    : handle_(reinterpret_cast<mpv_handle*>(handle)),
      width_(configuration.width),
      height_(configuration.height),
      configuration_(configuration),
      registrar_(registrar),
      thread_pool_ref_(thread_pool_ref) {
  // The constructor must be invoked through the thread pool, because
  // |ANGLESurfaceManager| & libmpv render context creation can conflict with
  // the existing |Render| or |Resize| calls from another |VideoOutput|
  // instances (which will result in access violation).
  auto future = thread_pool_ref_->Post([&]() {
    mpv_set_option_string(handle_, "video-sync", "audio");
    mpv_set_option_string(handle_, "video-timing-offset", "0");
    // First try to initialize video playback with hardware acceleration &
    // |ANGLESurfaceManager|, use S/W API as fallback.
    auto is_hardware_acceleration_enabled = false;
    // Attempt to use H/W rendering.
    if (configuration.enable_hardware_acceleration) {
      try {
        // OpenGL context needs to be set before |mpv_render_context_create|.
        surface_manager_ = std::make_unique<ANGLESurfaceManager>(
            static_cast<int32_t>(width_.value_or(1)),
            static_cast<int32_t>(height_.value_or(1)));
        surface_manager_->MakeCurrent(true);
        Resize(width_.value_or(1), height_.value_or(1));
        mpv_opengl_init_params gl_init_params{
            [](auto, auto name) {
              return reinterpret_cast<void*>(eglGetProcAddress(name));
            },
            nullptr,
        };
        mpv_render_param params[] = {
            {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
            {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl_init_params},
            {MPV_RENDER_PARAM_INVALID, nullptr},
        };
        // Create render context.
        if (mpv_render_context_create(&render_context_, handle_, params) == 0) {
          mpv_render_context_set_update_callback(
              render_context_,
              [](void* context) {
                // Notify Flutter that a new frame is available. The actual
                // rendering will take place in the |Render| method, which will
                // be called by Flutter on the render thread.
                auto that = reinterpret_cast<VideoOutput*>(context);
                that->NotifyRender();
              },
              reinterpret_cast<void*>(this));
          // Set flag to true, indicating that H/W rendering is supported.
          is_hardware_acceleration_enabled = true;
          std::cout << "media_kit: VideoOutput: Using H/W rendering."
                    << std::endl;
        }
      } catch (...) {
        // Do nothing.
        // Likely received an |std::runtime_error| from |ANGLESurfaceManager|,
        // which indicates that H/W rendering is not supported.
      }
    }
    if (!is_hardware_acceleration_enabled) {
      std::cout << "media_kit: VideoOutput: Using S/W rendering." << std::endl;
      // What is left of an attempt to use H/W rendering. Dart does not know
      // these textures yet, so the engine never asks for them.
      for (const auto& texture : textures_) {
        Unregister(texture);
      }
      textures_.clear();
      current_ = nullptr;
      surface_manager_.reset(nullptr);
      Resize(width_.value_or(1), height_.value_or(1));
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_SW},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      if (mpv_render_context_create(&render_context_, handle_, params) == 0) {
        mpv_render_context_set_update_callback(
            render_context_,
            [](void* context) {
              // Notify Flutter that a new frame is available. The actual
              // rendering will take place in the |Render| method, which will be
              // called by Flutter on the render thread.
              auto that = reinterpret_cast<VideoOutput*>(context);
              that->NotifyRender();
            },
            reinterpret_cast<void*>(this));
      }
    }
  });
  future.wait();
}

VideoOutput::~VideoOutput() {
  destroyed_ = true;
  // libmpv does not call back once this returns.
  if (render_context_ != nullptr) {
    mpv_render_context_set_update_callback(render_context_, nullptr, nullptr);
  }
  // Kinolune (BUG-351): a |Resize| that runs right now registers one more
  // texture. Wait for it; the tasks after it see |destroyed_|.
  thread_pool_ref_->Post([]() {}).wait();
  // Wait until the raster thread is done with every texture.
  std::vector<std::future<void>> gone;
  for (const auto& texture : textures_) {
    auto promise = std::make_shared<std::promise<void>>();
    gone.emplace_back(promise->get_future());
    Unregister(texture, [promise]() { promise->set_value(); });
  }
  for (auto& future : gone) {
    future.wait();
  }
  // One more task: the ones posted before it are over when it runs & won't
  // reference the dead object anymore. Free (call destructor)
  // |ANGLESurfaceManager| through the thread pool as well. This will ensure
  // synchronized EGL or ANGLE usage & won't conflict with |Render| or
  // |CheckAndResize| of other |VideoOutput|s.
  thread_pool_ref_
      ->Post([&]() {
        std::cout << "VideoOutput::~VideoOutput: "
                  << reinterpret_cast<int64_t>(handle_) << std::endl;
        current_ = nullptr;
        textures_.clear();
        surface_manager_.reset(nullptr);
      })
      .wait();

  thread_pool_ref_->Post([render_context = render_context_]() {
    mpv_render_context_free(render_context);
  });
}

void VideoOutput::NotifyRender() {
  if (destroyed_) {
    return;
  }
  thread_pool_ref_->Post(std::bind(&VideoOutput::CheckAndResize, this));
  thread_pool_ref_->Post(std::bind(&VideoOutput::Render, this));
}

void VideoOutput::Render() {
  if (destroyed_ || current_ == nullptr) {
    return;
  }
  if (surface_manager_ != nullptr) {
    // H/W
    surface_manager_->Draw([&]() {
      mpv_opengl_fbo fbo{
          0,
          surface_manager_->width(),
          surface_manager_->height(),
          0,
      };
      mpv_render_param params[]{
          {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      mpv_render_context_render(render_context_, params);
    });
  } else {
    // S/W
    int32_t size[]{
        static_cast<int32_t>(current_->width),
        static_cast<int32_t>(current_->height),
    };
    size_t pitch = 4 * static_cast<size_t>(size[0]);
    mpv_render_param params[]{
        {MPV_RENDER_PARAM_SW_SIZE, size},
        {MPV_RENDER_PARAM_SW_FORMAT, "rgb0"},
        {MPV_RENDER_PARAM_SW_STRIDE, &pitch},
        {MPV_RENDER_PARAM_SW_POINTER, current_->buffer.get()},
        {MPV_RENDER_PARAM_INVALID, nullptr},
    };
    mpv_render_context_render(render_context_, params);
  }
  if (announce_ && surface_manager_ != nullptr) {
    surface_manager_->ReadAndWait();
  }
  // Notify Flutter that a new frame is available.
  registrar_->texture_registrar()->MarkTextureFrameAvailable(current_->id);
  if (announce_) {
    // Kinolune (BUG-351): only now, so that the first thing Dart shows with the
    // new ID is a picture.
    announce_ = false;
    texture_update_callback_(current_->id, current_->width, current_->height);
    if (surface_manager_ != nullptr) {
      surface_manager_->Trim();
    }
  }
}

void VideoOutput::SetTextureUpdateCallback(
    std::function<void(int64_t, int64_t, int64_t)> callback) {
  thread_pool_ref_
      ->Post([&]() {
        texture_update_callback_ = callback;
        announce_ = false;
        texture_update_callback_(current_ != nullptr ? current_->id : 0,
                                 GetVideoWidth(), GetVideoHeight());
      })
      .wait();
}

void VideoOutput::SetSize(std::optional<int64_t> width,
                          std::optional<int64_t> height) {
  thread_pool_ref_->Post([&, width, height]() {
    if (destroyed_) {
      return;
    }
    if (width.has_value()) {
      // H/W
      if (surface_manager_ != nullptr) {
        width_ = width.value();
      } else {
        // S/W
        // Limit width if software rendering is being used.
        width_ = std::clamp(width.value(), static_cast<int64_t>(0),
                            static_cast<int64_t>(SW_RENDERING_MAX_WIDTH));
      }
    } else {
      width_ = std::nullopt;
    }
    if (height.has_value()) {
      // H/W
      if (surface_manager_ != nullptr) {
        height_ = height.value();
      } else {
        // S/W
        // Limit width if software rendering is being used.
        height_ = std::clamp(height.value(), static_cast<int64_t>(0),
                             static_cast<int64_t>(SW_RENDERING_MAX_HEIGHT));
      }
    } else {
      height_ = std::nullopt;
    }
    // Kinolune (PLAY-DSK-010): a paused video gets its new size too, not only
    // with its next frame.
    if (current_ != nullptr && surface_manager_ != nullptr &&
        surface_manager_->width() > 1) {
      NotifyRender();
    }
  });
}

void VideoOutput::CheckAndResize() {
  if (destroyed_) {
    return;
  }
  // Check if a new texture with different dimensions is needed.
  auto required_width = GetVideoWidth(), required_height = GetVideoHeight();
  if (required_width < 1 || required_height < 1) {
    // Invalid.
    return;
  }
  int64_t current_width = -1, current_height = -1;
  if (surface_manager_ != nullptr) {
    current_width = surface_manager_->width();
    current_height = surface_manager_->height();
  } else if (current_ != nullptr) {
    current_width = current_->width;
    current_height = current_->height;
  }
  // Currently rendered video output dimensions.
  // Either H/W or S/W rendered.
  assert(current_width > 0);
  assert(current_height > 0);
  if (required_width == current_width && required_height == current_height) {
    // No creation of new texture required.
    return;
  }
  Resize(required_width, required_height);
}

void VideoOutput::Resize(int64_t required_width, int64_t required_height) {
  std::cout << required_width << " " << required_height << std::endl;
  if (current_ != nullptr) {
    if (surface_manager_ != nullptr) {
      // The last frame may not have been asked for yet.
      surface_manager_->Read();
    }
    current_->current = false;
    current_ = nullptr;
  }
  auto texture = std::make_shared<VideoOutputTexture>();
  // The engine calls back only while |texture| is registered.
  auto* raw = texture.get();
  texture->serial = ++next_serial_;
  texture->width = required_width;
  texture->height = required_height;
  if (surface_manager_ != nullptr) {
    // H/W
    // Destroy internal ID3D11Texture2D & EGLSurface & create new with updated
    // dimensions while preserving previous EGLDisplay & EGLContext.
    surface_manager_->SetSize(static_cast<int32_t>(required_width),
                              static_cast<int32_t>(required_height));
    texture->d3d_texture = surface_manager_->texture();
    auto& surface = texture->surface;
    surface.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
    surface.handle = surface_manager_->handle();
    surface.width = surface.visible_width = surface_manager_->width();
    surface.height = surface.visible_height = surface_manager_->height();
    surface.release_context = nullptr;
    surface.release_callback = [](void*) {};
    surface.format = kFlutterDesktopPixelFormatBGRA8888;
    texture->variant =
        std::make_unique<flutter::TextureVariant>(flutter::GpuSurfaceTexture(
            kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
            [this, raw](auto, auto) {
              if (raw->current) {
                surface_manager_->Read();
              }
              OnTextureShown(raw);
              return &raw->surface;
            }));
  } else {
    // S/W
    texture->buffer = std::make_unique<uint8_t[]>(
        static_cast<size_t>(required_width * required_height * 4));
    auto& pixels = texture->pixels;
    pixels.buffer = texture->buffer.get();
    pixels.width = static_cast<size_t>(required_width);
    pixels.height = static_cast<size_t>(required_height);
    pixels.release_context = nullptr;
    pixels.release_callback = [](void*) {};
    texture->variant = std::make_unique<flutter::TextureVariant>(
        flutter::PixelBufferTexture([this, raw](auto, auto) {
          OnTextureShown(raw);
          return &raw->pixels;
        }));
  }
  // Register new texture.
  texture->id = registrar_->texture_registrar()->RegisterTexture(
      texture->variant.get());
  std::cout << "media_kit: VideoOutput: Create Texture: " << texture->id
            << std::endl;
  textures_.push_back(texture);
  current_ = std::move(texture);
  announce_ = true;
  // The first one is on the screen: let the next one go, not that.
  while (textures_.size() > kMaxTextures) {
    Unregister(textures_[1]);
    textures_.erase(textures_.begin() + 1);
  }
}

void VideoOutput::OnTextureShown(VideoOutputTexture* texture) {
  if (!texture->shown.exchange(true)) {
    thread_pool_ref_->Post(
        [this, serial = texture->serial]() { DropTexturesBefore(serial); });
  }
}

void VideoOutput::DropTexturesBefore(int64_t serial) {
  if (destroyed_) {
    return;
  }
  while (!textures_.empty() && textures_.front()->serial < serial) {
    Unregister(textures_.front());
    textures_.pop_front();
  }
}

void VideoOutput::Unregister(std::shared_ptr<VideoOutputTexture> texture,
                             std::function<void()> on_gone) {
  // The callback may run after |this| is gone: it owns all that it needs.
  registrar_->texture_registrar()->UnregisterTexture(
      texture->id, [texture, on_gone]() {
        std::cout << "media_kit: VideoOutput: Free Texture: " << texture->id
                  << std::endl;
        if (on_gone) {
          on_gone();
        }
      });
}

int64_t VideoOutput::GetVideoWidth() {
  // Fixed width.
  if (width_) {
    return width_.value();
  }
  // Video resolution dependent width.
  int64_t width = 0;
  int64_t height = 0;

  mpv_node params{};
  mpv_get_property(handle_, "video-out-params", MPV_FORMAT_NODE, &params);

  int64_t dw = 0, dh = 0, rotate = 0;
  if (params.format == MPV_FORMAT_NODE_MAP) {
    for (int32_t i = 0; i < params.u.list->num; i++) {
      char* key = params.u.list->keys[i];
      auto value = params.u.list->values[i];
      if (value.format == MPV_FORMAT_INT64) {
        if (strcmp(key, "dw") == 0) {
          dw = value.u.int64;
        }
        if (strcmp(key, "dh") == 0) {
          dh = value.u.int64;
        }
        if (strcmp(key, "rotate") == 0) {
          rotate = value.u.int64;
        }
      }
    }
    mpv_free_node_contents(&params);
  }

  width = rotate == 0 || rotate == 180 ? dw : dh;
  height = rotate == 0 || rotate == 180 ? dh : dw;

  if (surface_manager_ == nullptr) {
    // Make sure |width| & |height| fit between |SW_RENDERING_MAX_WIDTH| &
    // |SW_RENDERING_MAX_HEIGHT| while maintaining aspect-ratio.
    if (width >= SW_RENDERING_MAX_WIDTH) {
      return SW_RENDERING_MAX_WIDTH;
    }
    if (height >= SW_RENDERING_MAX_HEIGHT) {
      return width / height * SW_RENDERING_MAX_HEIGHT;
    }
  }

  return width;
}

int64_t VideoOutput::GetVideoHeight() {
  // Fixed height.
  if (height_) {
    return height_.value();
  }
  // Video resolution dependent height.
  int64_t width = 0;
  int64_t height = 0;

  mpv_node params{};
  mpv_get_property(handle_, "video-out-params", MPV_FORMAT_NODE, &params);

  int64_t dw = 0, dh = 0, rotate = 0;
  if (params.format == MPV_FORMAT_NODE_MAP) {
    for (int32_t i = 0; i < params.u.list->num; i++) {
      char* key = params.u.list->keys[i];
      auto value = params.u.list->values[i];
      if (value.format == MPV_FORMAT_INT64) {
        if (strcmp(key, "dw") == 0) {
          dw = value.u.int64;
        }
        if (strcmp(key, "dh") == 0) {
          dh = value.u.int64;
        }
        if (strcmp(key, "rotate") == 0) {
          rotate = value.u.int64;
        }
      }
    }
    mpv_free_node_contents(&params);
  }

  width = rotate == 0 || rotate == 180 ? dw : dh;
  height = rotate == 0 || rotate == 180 ? dh : dw;

  if (surface_manager_ == nullptr) {
    // Make sure |width| & |height| fit between |SW_RENDERING_MAX_WIDTH| &
    // |SW_RENDERING_MAX_HEIGHT| while maintaining aspect-ratio.
    if (height >= SW_RENDERING_MAX_HEIGHT) {
      return SW_RENDERING_MAX_HEIGHT;
    }
    if (width >= SW_RENDERING_MAX_WIDTH) {
      return height / width * SW_RENDERING_MAX_WIDTH;
    }
  }

  return height;
}
