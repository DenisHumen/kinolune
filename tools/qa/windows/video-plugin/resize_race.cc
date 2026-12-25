// SPDX-License-Identifier: MPL-2.0
//
// The app's own VideoOutput with the real libmpv and ANGLE, without a window:
// a stand-in for the engine's texture registry asks for the picture on its
// own thread, as the raster thread does, while the video opens and gets the
// size of the window.
//   resize_race <film> <openings> <frames per second> [ms before closing]
//               [sizes per opening] [sw]
// Exit code 0: every opening showed a picture, the last size came (looked at
// from 400 ms before closing) & no frame was blank after the first picture;
// 1: anything of that failed (the film must not be black). A race ends the
// process instead (0xC0000409, abort) with "ABORT" on stderr. "sw": without the
// video card.
#include "video_output.h"

#include <atomic>
#include <csignal>
#include <cstdio>
#include <list>
#include <map>
#include <string>
#include <dxgi1_4.h>
#include <psapi.h>
#pragma comment(lib, "psapi.lib")
#pragma comment(lib, "dxgi.lib")

struct Registry {
  std::mutex m;
  std::map<int64_t, FlutterDesktopTextureInfo> textures;
  std::list<std::function<void()>> tasks;
  std::atomic<int64_t> next{1000};
  std::atomic<bool> stop{false};
  // What the widget tree shows: the number Dart was told last.
  std::atomic<int64_t> told{0};
  std::atomic<long> frames{0}, blank{0};
} g;

extern "C" {
FlutterDesktopTextureRegistrarRef FlutterDesktopRegistrarGetTextureRegistrar(
    FlutterDesktopPluginRegistrarRef) {
  return reinterpret_cast<FlutterDesktopTextureRegistrarRef>(&g);
}
FlutterDesktopMessengerRef FlutterDesktopPluginRegistrarGetMessenger(
    FlutterDesktopPluginRegistrarRef) {
  return nullptr;
}
FlutterDesktopViewRef FlutterDesktopPluginRegistrarGetView(
    FlutterDesktopPluginRegistrarRef) {
  return nullptr;
}
int64_t FlutterDesktopTextureRegistrarRegisterExternalTexture(
    FlutterDesktopTextureRegistrarRef, const FlutterDesktopTextureInfo* i) {
  auto id = g.next++;
  std::lock_guard<std::mutex> l(g.m);
  g.textures[id] = *i;
  return id;
}
// The engine forgets the texture on the raster thread, then calls back there.
void FlutterDesktopTextureRegistrarUnregisterExternalTexture(
    FlutterDesktopTextureRegistrarRef, int64_t id, void (*cb)(void*), void* d) {
  std::lock_guard<std::mutex> l(g.m);
  g.tasks.push_back([=] {
    {
      std::lock_guard<std::mutex> l2(g.m);
      g.textures.erase(id);
    }
    if (cb) cb(d);
  });
}
bool FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
    FlutterDesktopTextureRegistrarRef, int64_t) {
  return true;
}
}

// The square in the middle of the picture that is looked at. A smaller texture
// is the empty one a player starts with.
static constexpr int kSide = 64;

// Whether the square, four bytes a pixel, has anything but black. The fourth
// byte is not a colour.
static bool HasLight(const uint8_t* square, size_t pitch) {
  for (int row = 0; row < kSide; row++) {
    for (int i = 0; i < kSide * 4; i++) {
      if (i % 4 != 3 && square[row * pitch + i] > 12) return true;
    }
  }
  return false;
}

// Opens the shared texture with a device of its own, as Flutter does, & looks
// at the middle of the picture.
class Viewer {
 public:
  Viewer() {
    D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, nullptr, 0,
                      D3D11_SDK_VERSION, &device_, nullptr, &context_);
    D3D11_TEXTURE2D_DESC d{};
    d.Width = d.Height = kSide;
    d.MipLevels = d.ArraySize = d.SampleDesc.Count = 1;
    d.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    d.Usage = D3D11_USAGE_STAGING;
    d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    device_->CreateTexture2D(&d, nullptr, &copy_);
  }

  bool HasPicture(int64_t id, const FlutterDesktopGpuSurfaceDescriptor* d) {
    if (!d || !d->handle) return false;
    if (id != id_) {
      texture_ = nullptr;
      if (FAILED(device_->OpenSharedResource(d->handle,
                                             IID_PPV_ARGS(&texture_)))) {
        return false;
      }
      id_ = id;
    }
    const UINT x = static_cast<UINT>(d->width - kSide) / 2;
    const UINT y = static_cast<UINT>(d->height - kSide) / 2;
    D3D11_BOX box{x, y, 0, x + kSide, y + kSide, 1};
    context_->CopySubresourceRegion(copy_.Get(), 0, 0, 0, 0, texture_.Get(), 0,
                                    &box);
    D3D11_MAPPED_SUBRESOURCE m{};
    if (FAILED(context_->Map(copy_.Get(), 0, D3D11_MAP_READ, 0, &m))) {
      return false;
    }
    const bool light =
        HasLight(static_cast<const uint8_t*>(m.pData), m.RowPitch);
    context_->Unmap(copy_.Get(), 0);
    return light;
  }

 private:
  Microsoft::WRL::ComPtr<ID3D11Device> device_;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> context_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> copy_, texture_;
  int64_t id_ = 0;
};

static bool HasPicture(const FlutterDesktopPixelBuffer* d) {
  if (!d || !d->buffer) return false;
  // Read all of it, as the upload to the video card does.
  volatile uint8_t sink = 0;
  for (size_t n = 0; n < d->width * d->height * 4; n += 64) sink = d->buffer[n];
  const size_t pitch = d->width * 4;
  return HasLight(d->buffer + (d->height - kSide) / 2 * pitch +
                      (d->width - kSide) / 2 * 4,
                  pitch);
}

static void Memory(const char* what, int n) {
  PROCESS_MEMORY_COUNTERS_EX m{sizeof(m)};
  GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS*)&m,
                       sizeof(m));
  DWORD h = 0;
  GetProcessHandleCount(GetCurrentProcess(), &h);
  Microsoft::WRL::ComPtr<IDXGIFactory1> factory;
  Microsoft::WRL::ComPtr<IDXGIAdapter1> adapter;
  Microsoft::WRL::ComPtr<IDXGIAdapter3> adapter3;
  DXGI_QUERY_VIDEO_MEMORY_INFO v{};
  if (SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))) &&
      SUCCEEDED(factory->EnumAdapters1(0, &adapter)) &&
      SUCCEEDED(adapter.As(&adapter3))) {
    adapter3->QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &v);
  }
  fprintf(stderr,
          "%4d %s, %ld frames, %ld blank, private %llu MB, video memory %llu "
          "MB, handles %lu\n",
          n, what, g.frames.load(), g.blank.load(),
          (unsigned long long)(m.PrivateUsage >> 20),
          (unsigned long long)(v.CurrentUsage >> 20), h);
}

// How long |done| took, in ms, or -1: not in half a minute. When several
// programs fight for the card, libmpv may draw one frame for seconds: that is
// late, not lost.
static int WaitFor(const std::function<bool()>& done) {
  const auto start = GetTickCount64();
  while (!done()) {
    if (GetTickCount64() - start > 30000) return -1;
    Sleep(5);
  }
  return static_cast<int>(GetTickCount64() - start);
}

static void Raster(int fps) {
  int64_t shown = 0;
  Viewer viewer;
  auto t = std::chrono::steady_clock::now();
  while (!g.stop) {
    for (;;) {
      std::function<void()> f;
      {
        std::lock_guard<std::mutex> l(g.m);
        if (g.tasks.empty()) break;
        f = g.tasks.front();
        g.tasks.pop_front();
      }
      f();
    }
    // Dart builds with the number it knows, the raster thread draws that a
    // frame later.
    const auto id = shown;
    shown = g.told;
    if (id) {
      FlutterDesktopTextureInfo i{};
      {
        std::lock_guard<std::mutex> l(g.m);
        auto it = g.textures.find(id);
        if (it != g.textures.end()) i = it->second;
      }
      bool picture = false, start = false;
      if (i.type == kFlutterDesktopGpuSurfaceTexture &&
          i.gpu_surface_config.callback) {
        auto* d = i.gpu_surface_config.callback(1211, 681,
                                                i.gpu_surface_config.user_data);
        start = d && (d->width < kSide || d->height < kSide);
        picture = !start && viewer.HasPicture(id, d);
      } else if (i.pixel_buffer_config.callback) {
        auto* d = i.pixel_buffer_config.callback(
            1211, 681, i.pixel_buffer_config.user_data);
        start = d && (d->width < kSide || d->height < kSide);
        picture = !start && HasPicture(d);
      }
      // No picture is expected before the first one; that it came at all is
      // checked for every opening.
      if (!start) {
        g.frames++;
        if (!picture) g.blank++;
      }
    }
    t += std::chrono::microseconds(1000000 / fps);
    std::this_thread::sleep_until(t);
  }
}

int main(int argc, char** argv) {
  if (argc < 4) {
    fprintf(stderr, "resize_race <film> <openings> <fps> [ms] [sizes] [sw]\n");
    return 2;
  }
  // What abort() says, and where: into the log, not into a window.
  _set_error_mode(_OUT_TO_STDERR);
  signal(SIGABRT, [](int) {
    void* at[24];
    const int n = CaptureStackBackTrace(0, 24, at, nullptr);
    fprintf(stderr, "ABORT, base %p:", (void*)GetModuleHandle(nullptr));
    for (int i = 0; i < n; i++) fprintf(stderr, " %p", at[i]);
    fprintf(stderr, "\n");
  });
  setvbuf(stderr, nullptr, _IONBF, 0);
  timeBeginPeriod(1);
  const int openings = atoi(argv[2]), fps = atoi(argv[3]);
  const int wait = argc > 4 ? atoi(argv[4]) : 400;
  const int sizes = argc > 5 ? atoi(argv[5]) : 1;
  const bool software = argc > 6 && !strcmp(argv[6], "sw");
  auto registrar = std::make_unique<flutter::PluginRegistrarWindows>(
      reinterpret_cast<FlutterDesktopPluginRegistrarRef>(&g));
  std::thread raster(Raster, fps);
  ThreadPool pool(1);
  int failed = 0;
  std::string decoder = "-";
  for (int n = 1; n <= openings; n++) {
    auto* mpv = mpv_create();
    mpv_set_option_string(mpv, "vo", "libmpv");
    mpv_set_option_string(mpv, "ao", "null");
    mpv_set_option_string(mpv, "mute", "yes");
    mpv_set_option_string(mpv, "hwdec", software ? "no" : "d3d11va");
    mpv_set_option_string(mpv, "loop-file", "inf");
    mpv_set_option_string(mpv, "config", "no");
    mpv_initialize(mpv);
    std::atomic<int64_t> width{0}, height{0};
    std::atomic<bool> open{true};
    {
      VideoOutput out(
          reinterpret_cast<int64_t>(mpv),
          VideoOutputConfiguration{std::nullopt, std::nullopt, !software},
          registrar.get(), &pool);
      out.SetTextureUpdateCallback([&](int64_t id, int64_t w, int64_t h) {
        width = w;
        height = h;
        if (open) g.told = id;
      });
      const char* cmd[] = {"loadfile", argv[1], nullptr};
      mpv_command(mpv, cmd);
      const int shown = WaitFor([&] { return width >= 100; });
      if (shown < 0) fprintf(stderr, "opening %d: no picture\n", n);
      if (shown > 3000) fprintf(stderr, "opening %d: %d ms\n", n, shown);
      int64_t last_width = 0, last_height = 0;
      // Sizes 16 ms apart, as while the edge of the window is dragged.
      for (int i = 0; i < sizes; i++) {
        if (i) Sleep(16);
        if (i && i % 150 == 0) Memory("sizes", i);
        last_width = 1211 - i % 25 * 14;
        last_height = 681 - i % 25 * 8;
        out.SetSize(last_width, last_height);
      }
      Sleep(wait);
      // A quick closing may well come before the new size.
      int late = 0;
      if (shown >= 0 && wait >= 400 && sizes) {
        late = WaitFor(
            [&] { return width == last_width && height == last_height; });
        if (late < 0) fprintf(stderr, "opening %d: old size\n", n);
        if (late > 0) {
          fprintf(stderr, "opening %d: the last size %d ms late\n", n, late);
        }
      }
      if (shown < 0 || late < 0) failed++;
      // "no": on the processor. An old libmpv ends there without a word.
      if (char* s = mpv_get_property_string(mpv, "hwdec-current")) {
        decoder = s;
        mpv_free(s);
      }
      open = false;  // The page is closed before the player.
      g.told = 0;
      Sleep(40);
    }
    // The render context goes on the pool; libmpv ends after it.
    pool.Post([] {}).wait();
    mpv_terminate_destroy(mpv);
    if (n % 20 == 0) Memory("openings", n);
  }
  g.stop = true;
  raster.join();
  fprintf(stderr,
          "done: %d openings, %d failed, %ld frames, %ld blank, decoder %s\n",
          openings, failed, g.frames.load(), g.blank.load(), decoder.c_str());
  fflush(stdout);
  // No frames: nothing was looked at.
  _exit(failed || g.blank || !g.frames ? 1 : 0);
}
