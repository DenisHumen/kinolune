// SPDX-License-Identifier: MPL-2.0
//
// The app's own VideoOutput with the real libmpv and ANGLE, without a window:
// a stand-in for the engine's texture registry asks for the picture on its
// own thread, as the raster thread does, while the video opens and gets the
// size of the window.
//   resize_race <film> <openings> <frames per second> [ms before closing]
//               [sizes per opening] [sw]
// Exit code 0: every opening went through & no frame was blank after the first
// picture; 1: there were blank frames. A race ends the process instead
// (0xC0000409, abort) with "ABORT" on stderr. "sw": without the video card.
#include "video_output.h"

#include <atomic>
#include <csignal>
#include <cstdio>
#include <list>
#include <map>
#include <psapi.h>
#pragma comment(lib, "psapi.lib")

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

static void Raster(int fps) {
  int64_t shown = 0;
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
      bool picture = false;
      if (i.type == kFlutterDesktopGpuSurfaceTexture &&
          i.gpu_surface_config.callback) {
        auto* d = i.gpu_surface_config.callback(1211, 681,
                                                i.gpu_surface_config.user_data);
        picture = d && d->handle;
      } else if (i.pixel_buffer_config.callback) {
        auto* d = i.pixel_buffer_config.callback(
            1211, 681, i.pixel_buffer_config.user_data);
        // Read it as the upload to the video card does.
        long sum = 0;
        if (d) {
          for (size_t n = 0; n < d->width * d->height * 4; n += 64)
            sum += d->buffer[n];
        }
        picture = d && sum >= 0;
      }
      g.frames++;
      if (!picture) g.blank++;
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
  for (int n = 1; n <= openings; n++) {
    auto* mpv = mpv_create();
    mpv_set_option_string(mpv, "vo", "libmpv");
    mpv_set_option_string(mpv, "ao", "null");
    mpv_set_option_string(mpv, "mute", "yes");
    mpv_set_option_string(mpv, "hwdec", software ? "no" : "d3d11va");
    mpv_set_option_string(mpv, "loop-file", "inf");
    mpv_set_option_string(mpv, "config", "no");
    mpv_initialize(mpv);
    std::atomic<int64_t> width{0};
    std::atomic<bool> open{true};
    {
      VideoOutput out(
          reinterpret_cast<int64_t>(mpv),
          VideoOutputConfiguration{std::nullopt, std::nullopt, !software},
          registrar.get(), &pool);
      out.SetTextureUpdateCallback([&](int64_t id, int64_t w, int64_t) {
        width = w;
        if (open) g.told = id;
      });
      const char* cmd[] = {"loadfile", argv[1], nullptr};
      mpv_command(mpv, cmd);
      for (int i = 0; i < 1000 && width < 100; i++) Sleep(5);
      if (width < 100) fprintf(stderr, "opening %d: no picture\n", n);
      // Sizes 16 ms apart, as while the edge of the window is dragged.
      for (int i = 0; i < sizes; i++) {
        if (i) Sleep(16);
        out.SetSize(1211 - i % 25 * 14, 681 - i % 25 * 8);
      }
      Sleep(wait);
      open = false;  // The page is closed before the player.
      g.told = 0;
      Sleep(40);
    }
    // The render context goes on the pool; libmpv ends after it.
    pool.Post([] {}).wait();
    mpv_terminate_destroy(mpv);
    if (n % 20 == 0) {
      PROCESS_MEMORY_COUNTERS_EX m{sizeof(m)};
      GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS*)&m,
                           sizeof(m));
      DWORD h = 0;
      GetProcessHandleCount(GetCurrentProcess(), &h);
      fprintf(stderr,
              "%d openings, %ld frames asked, %ld blank, private "
              "%llu MB, handles %lu\n",
              n, g.frames.load(), g.blank.load(),
              (unsigned long long)(m.PrivateUsage >> 20), h);
    }
  }
  g.stop = true;
  raster.join();
  fprintf(stderr, "done: %d openings, %ld frames, %ld blank\n", openings,
          g.frames.load(), g.blank.load());
  fflush(stdout);
  _exit(g.blank ? 1 : 0);
}
