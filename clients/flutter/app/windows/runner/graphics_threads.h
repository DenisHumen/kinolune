// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_GRAPHICS_THREADS_H_
#define RUNNER_GRAPHICS_THREADS_H_

#include <windows.h>

// BUG-830: the NVIDIA driver gives the work of a Direct3D device to a thread of
// its own ("threaded optimization"). Now and then, about one start in forty,
// the two lose each other's signal while Flutter uploads its first pictures:
// the thread of Flutter waits for the one of the driver, which waits for work,
// and the window stands still for good. Direct3D has a flag for programs that
// do badly with such threads, and Flutter has no way to ask for it.
namespace graphics_threads {

// Every device that |module| makes from now on comes with the flag, on a card
// of NVIDIA. Before the engine starts. False when the module does not look for
// functions in the usual way: then all is as it was.
bool KeepDriverOnOneThread(HMODULE module);

}  // namespace graphics_threads

#endif  // RUNNER_GRAPHICS_THREADS_H_
