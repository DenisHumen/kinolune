#include <dlfcn.h>
#include <limits.h>
#include <malloc.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include <string>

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

int main(int argc, char** argv) {
  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "--notice-agent") == 0) return run_notice_agent();
  }
  // BUG-001: at most two glibc malloc arenas. Every player starts about a
  // hundred libmpv/FFmpeg threads; with an arena per thread (up to 8 per
  // core) glibc kept the freed buffers of every closed player, and memory
  // grew with each open and close. Set before any thread starts.
  mallopt(M_ARENA_MAX, 2);
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
