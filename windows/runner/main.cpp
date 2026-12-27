#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

// WP-03: Window class name registered by Win32Window in win32_window.cpp.
// Must stay in sync with kWindowClassName declared there.
constexpr const wchar_t kInkPaperWindowClassName[] =
    L"FLUTTER_RUNNER_WIN32_WINDOW";

// WP-03: Single-instance mutex name. A second launch detects the mutex,
// brings the existing window to the foreground and exits immediately.
constexpr const wchar_t kSingleInstanceMutexName[] =
    L"Local\\InkPaper_SingleInstance_Mutex";

// Window title: InkPaper (Chinese subtitle via \u escapes to stay ASCII-only).
// Used both when creating the window and when locating the existing window
// from a second launch, so other Flutter Windows apps are never restored.
constexpr const wchar_t kInkPaperWindowTitle[] =
    L"InkPaper \u5C0F\u7EB8\u7B14\u8BB0";

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // WP-03: Enforce a single running instance. The mutex handle stays open for
  // the whole process lifetime and is released when this process exits.
  HANDLE single_instance_mutex =
      ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutexName);
  const DWORD mutex_error = ::GetLastError();
  if (mutex_error == ERROR_ALREADY_EXISTS ||
      mutex_error == ERROR_ACCESS_DENIED) {
    // Another instance owns the mutex: locate its top-level window by class
    // name, restore and foreground it, then leave without creating a second
    // window or starting the Flutter engine. If the window cannot be found
    // we still exit, instead of launching a duplicate instance.
    HWND existing_window =
        ::FindWindowW(kInkPaperWindowClassName, kInkPaperWindowTitle);
    if (existing_window != nullptr) {
      ::ShowWindow(existing_window,
                   ::IsIconic(existing_window) ? SW_RESTORE : SW_SHOW);
      ::SetForegroundWindow(existing_window);
    }
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return 0;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  bool start_hidden = false;
  for (const auto& arg : command_line_arguments) {
    if (arg == "--minimized") {
      start_hidden = true;
      break;
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, start_hidden);
  Win32Window::Point origin(40, 40);
  // Default window size for the three-pane desktop layout (1360x860).
  Win32Window::Size size(1360, 860);
  // Window title: InkPaper (Chinese subtitle via \u escapes to stay ASCII-only).
  if (!window.Create(kInkPaperWindowTitle, origin, size)) {
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance_mutex != nullptr) {
    ::CloseHandle(single_instance_mutex);
  }
  return EXIT_SUCCESS;
}
