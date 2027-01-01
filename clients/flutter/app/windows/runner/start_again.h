// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_START_AGAIN_H_
#define RUNNER_START_AGAIN_H_

#include <windows.h>

#include <string>
#include <vector>

// BUG-427: the app starts itself again in the place of a window that cannot
// draw any more.
namespace start_again {

// Where the old window was, for the new one.
struct Place {
  // The window when it is neither maximized nor minimized, in the coordinates
  // of SetWindowPlacement.
  RECT normal{};
  bool maximized = false;
  bool minimized = false;
};

Place PlaceOf(HWND window);

// The argument that carries |place| ("--place=…").
std::string ToArgument(const Place& place);

// Takes that argument out of |args|: it is not for Dart. False without one.
bool TakePlace(std::vector<std::string>* args, Place* place);

// Puts a window that is not shown yet there. Returns how to show it.
int PutTo(HWND window, const Place& place);

// Starts this program with |args| (UTF-8). It waits for this one to end.
bool Launch(const std::vector<std::string>& args);

// |args| as one command line that CommandLineToArgvW takes apart again.
std::wstring CommandLine(const std::wstring& program,
                         const std::vector<std::wstring>& args);

}  // namespace start_again

#endif  // RUNNER_START_AGAIN_H_
