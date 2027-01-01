// SPDX-License-Identifier: MPL-2.0
#include "start_again.h"

#include <cstdio>

namespace start_again {
namespace {

constexpr char kPlace[] = "--place=";

std::wstring Wide(const std::string& text) {
  const int length = ::MultiByteToWideChar(
      CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
  std::wstring wide(length > 0 ? static_cast<size_t>(length) : 0, L'\0');
  if (length > 0) {
    ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                          static_cast<int>(text.size()), wide.data(), length);
  }
  return wide;
}

// The rules of CommandLineToArgvW: a quote is escaped with a backslash, and so
// are the backslashes right before a quote.
void Quote(const std::wstring& arg, std::wstring* line) {
  line->push_back(L'"');
  size_t slashes = 0;
  for (const wchar_t c : arg) {
    if (c == L'\\') {
      ++slashes;
      continue;
    }
    line->append(c == L'"' ? slashes * 2 + 1 : slashes, L'\\');
    slashes = 0;
    line->push_back(c);
  }
  line->append(slashes * 2, L'\\');
  line->push_back(L'"');
}

}  // namespace

Place PlaceOf(HWND window) {
  Place place;
  WINDOWPLACEMENT now{};
  now.length = sizeof(now);
  if (::GetWindowPlacement(window, &now)) {
    place.normal = now.rcNormalPosition;
    place.minimized = now.showCmd == SW_SHOWMINIMIZED;
    place.maximized = now.showCmd == SW_SHOWMAXIMIZED ||
                      (place.minimized && (now.flags & WPF_RESTORETOMAXIMIZED));
  }
  return place;
}

std::string ToArgument(const Place& place) {
  char text[96];
  ::sprintf_s(text, "%s%ld,%ld,%ld,%ld,%d,%d", kPlace, place.normal.left,
              place.normal.top, place.normal.right, place.normal.bottom,
              place.maximized ? 1 : 0, place.minimized ? 1 : 0);
  return text;
}

bool TakePlace(std::vector<std::string>* args, Place* place) {
  for (auto it = args->begin(); it != args->end(); ++it) {
    if (it->rfind(kPlace, 0) != 0) {
      continue;
    }
    Place read;
    int maximized = 0;
    int minimized = 0;
    const int found = ::sscanf_s(
        it->c_str() + sizeof(kPlace) - 1, "%ld,%ld,%ld,%ld,%d,%d",
        &read.normal.left, &read.normal.top, &read.normal.right,
        &read.normal.bottom, &maximized, &minimized);
    args->erase(it);
    if (found != 6 || ::IsRectEmpty(&read.normal)) {
      return false;
    }
    read.maximized = maximized != 0;
    read.minimized = minimized != 0;
    *place = read;
    return true;
  }
  return false;
}

int PutTo(HWND window, const Place& place) {
  WINDOWPLACEMENT to{};
  to.length = sizeof(to);
  to.showCmd = SW_HIDE;
  to.rcNormalPosition = place.normal;
  // A monitor that is gone meanwhile: Windows keeps the window in sight.
  ::SetWindowPlacement(window, &to);
  return place.minimized   ? SW_SHOWMINNOACTIVE
         : place.maximized ? SW_SHOWMAXIMIZED
                           : SW_SHOWNORMAL;
}

std::wstring CommandLine(const std::wstring& program,
                         const std::vector<std::wstring>& args) {
  std::wstring line;
  Quote(program, &line);
  for (const auto& arg : args) {
    line.push_back(L' ');
    Quote(arg, &line);
  }
  return line;
}

bool Launch(const std::vector<std::string>& args) {
  std::wstring program(32768, L'\0');
  program.resize(::GetModuleFileNameW(nullptr, program.data(),
                                      static_cast<DWORD>(program.size())));
  if (program.empty()) {
    return false;
  }
  std::vector<std::wstring> wide;
  for (const auto& arg : args) {
    wide.push_back(Wide(arg));
  }
  std::wstring line = CommandLine(program, wide);
  STARTUPINFOW start{};
  start.cb = sizeof(start);
  PROCESS_INFORMATION started{};
  if (!::CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, FALSE,
                        0, nullptr, nullptr, &start, &started)) {
    return false;
  }
  ::CloseHandle(started.hThread);
  ::CloseHandle(started.hProcess);
  return true;
}

}  // namespace start_again
