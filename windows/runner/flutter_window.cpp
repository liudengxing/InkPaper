#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Do not show the window on the first Flutter frame here.
  // DesktopWindowService.applyRestoredGeometry shows and focuses the window
  // after hiding the native titlebar and applying restored bounds/maximized
  // state, preventing first-frame flash, shrink jump, and losing foreground.

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  if (!start_hidden_ && GetHandle() != nullptr) {
    fallback_timer_armed_ =
        SetTimer(GetHandle(), kStartupShowFallbackTimerId,
                 kStartupShowFallbackMs, nullptr) != 0;
  }

  return true;
}

void FlutterWindow::OnDestroy() {
  if (fallback_timer_armed_ && GetHandle() != nullptr) {
    KillTimer(GetHandle(), kStartupShowFallbackTimerId);
    fallback_timer_armed_ = false;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_SHOWWINDOW:
      if (wparam == TRUE && fallback_timer_armed_) {
        KillTimer(hwnd, kStartupShowFallbackTimerId);
        fallback_timer_armed_ = false;
      }
      break;
    case WM_TIMER:
      if (wparam == kStartupShowFallbackTimerId) {
        KillTimer(hwnd, kStartupShowFallbackTimerId);
        fallback_timer_armed_ = false;
        if (!start_hidden_ && !IsWindowVisible(hwnd)) {
          this->Show();
        }
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
