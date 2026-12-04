#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <malloc.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

#include <string>

#include "linux_gpu.h"
#include "my_application.h"

// SRV-023: `kinolune --notice-agent --data-dir <dir>` is the light agent
// that tells about new Kinolune servers on the LAN while the app is closed
// (started at login by an XDG Autostart entry the app writes). It runs in
// the Rust core, without Flutter and GTK: load the core library bundled
// next to the executable (`lib/libpa_frb.so`) and hand over. The core
// reads the arguments itself.
static int run_notice_agent() {
  char exe[PATH_MAX];
  ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (n <= 0) return 1;
  exe[n] = '\0';
  std::string dir(exe);
  dir = dir.substr(0, dir.find_last_of('/'));
  std::string lib = dir + "/lib/libpa_frb.so";
  void* core = dlopen(lib.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (core == nullptr) {
    fprintf(stderr, "notice agent: %s\n", dlerror());
    return 1;
  }
  using AgentMain = int (*)();
  auto agent_main =
      reinterpret_cast<AgentMain>(dlsym(core, "kinolune_notice_agent_main"));
  if (agent_main == nullptr) {
    fprintf(stderr, "notice agent: %s\n", dlerror());
    return 1;
  }
  return agent_main();
}

// BUG-029: raise the soft limit of open files to the hard one before any
// web view exists. A desktop session starts apps with a soft limit of 1024
// (hard 524288 under systemd); the WebKitGTK web processes of the Twitch
// embed inherit it, and a live stream opens new GStreamer pipelines, pipes
// and sockets at every ad break until the web process hits "Too many open
// files" and the player shows Error #2000. Firefox and Chromium do the same.
// GLib polls with poll(), not select(), so descriptors above 1024 are safe.
static void raise_open_files_limit() {
  struct rlimit limit;
  if (getrlimit(RLIMIT_NOFILE, &limit) != 0) return;
  // Never unlimited: some code sizes tables by the limit.
  const rlim_t cap = 1 << 20;
  rlim_t want = limit.rlim_max;
  if (want == RLIM_INFINITY || want > cap) want = cap;
  if (limit.rlim_cur != RLIM_INFINITY && limit.rlim_cur >= want) return;
  limit.rlim_cur = want;
  if (setrlimit(RLIMIT_NOFILE, &limit) != 0) {
    fprintf(stderr, "open files limit: %s\n", strerror(errno));
  }
}

int main(int argc, char** argv) {
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--notice-agent") == 0) return run_notice_agent();
  }
  // BUG-001: at most two glibc malloc arenas. Every player starts about a
  // hundred libmpv/FFmpeg threads; with an arena per thread (up to 8 per
  // core) glibc kept the freed buffers of every closed player, and memory
  // grew with each open and close. Set before any thread starts.
  mallopt(M_ARENA_MAX, 2);
  raise_open_files_limit();
  // BUG-068: GPU driver workarounds (NVIDIA), before any thread and view.
  linux_gpu_prepare_environment();
  linux_gpu_install_compositor_fix();
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
