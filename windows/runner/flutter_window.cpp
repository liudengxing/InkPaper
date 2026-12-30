#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#ifndef DWMWA_SYSTEMBACKDROP_TYPE
#define DWMWA_SYSTEMBACKDROP_TYPE 38
#endif

constexpr DWORD kBackdropNone = 1;       // DWMSBT_NONE
constexpr DWORD kBackdropMica = 2;       // DWMSBT_MAINWINDOW
constexpr DWORD kBackdropAcrylic = 3;    // DWMSBT_TRANSIENTWINDOW

// Reset any legacy Win10 SetWindowCompositionAttribute accent policy so it
// never overrides or conflicts with Win11 DWMWA_SYSTEMBACKDROP_TYPE.
void DisableLegacyCompositionAccent(HWND hwnd) {
  HMODULE user32 = ::GetModuleHandleA("user32.dll");
  if (user32 == nullptr) {
    return;
  }
  struct AccentPolicy {
    int accent_state;
    int flags;
    int gradient_color;
    int animation_id;
  };
  struct WindowCompositionAttribData {
    int attrib;
    PVOID data;
    ULONG size;
  };
  using SetWindowCompositionAttributeFn =
      BOOL(WINAPI*)(HWND, WindowCompositionAttribData*);
  auto set_comp_attr = reinterpret_cast<SetWindowCompositionAttributeFn>(
      ::GetProcAddress(user32, "SetWindowCompositionAttribute"));
  if (set_comp_attr == nullptr) {
    return;
  }
  AccentPolicy policy = {0, 0, 0, 0};  // ACCENT_DISABLED
  WindowCompositionAttribData data = {19, &policy, sizeof(policy)};
  set_comp_attr(hwnd, &data);
}

}  // namespace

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

  backdrop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "inkpaper/desktop_backdrop",
          &flutter::StandardMethodCodec::GetInstance());
  backdrop_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setBackdrop") {
          std::string mode = "none";
          bool dark = false;
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto mode_it = args->find(flutter::EncodableValue("mode"));
            if (mode_it != args->end()) {
              if (const auto* mode_str =
                      std::get_if<std::string>(&mode_it->second)) {
                mode = *mode_str;
              }
            }
            auto dark_it = args->find(flutter::EncodableValue("dark"));
            if (dark_it != args->end()) {
              if (const auto* dark_bool =
                      std::get_if<bool>(&dark_it->second)) {
                dark = *dark_bool;
              }
            }
          }
          const bool ok = ApplySystemBackdrop(mode, dark);
          result->Success(flutter::EncodableValue(ok));
          return;
        }
        result->NotImplemented();
      });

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
  if (backdrop_channel_) {
    backdrop_channel_->SetMethodCallHandler(nullptr);
    backdrop_channel_ = nullptr;
  }
  if (fallback_timer_armed_ && GetHandle() != nullptr) {
    KillTimer(GetHandle(), kStartupShowFallbackTimerId);
    fallback_timer_armed_ = false;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

bool FlutterWindow::ApplySystemBackdrop(const std::string& mode, bool dark) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return false;
  }

  DisableLegacyCompositionAccent(hwnd);

  const BOOL use_dark = dark ? TRUE : FALSE;
  ::DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &use_dark,
                          sizeof(use_dark));

  if (mode == "mica" || mode == "acrylic") {
    const MARGINS extend_margins = {-1, -1, -1, -1};
    ::DwmExtendFrameIntoClientArea(hwnd, &extend_margins);
    const DWORD backdrop_type =
        (mode == "acrylic") ? kBackdropAcrylic : kBackdropMica;
    const HRESULT hr = ::DwmSetWindowAttribute(
        hwnd, DWMWA_SYSTEMBACKDROP_TYPE, &backdrop_type, sizeof(backdrop_type));
    if (SUCCEEDED(hr)) {
      ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                         SWP_NOOWNERZORDER | SWP_NOACTIVATE |
                         SWP_FRAMECHANGED);
      return true;
    }
    // Fallback cleanly on Windows 10 or unsupported backdrop modes.
    const MARGINS reset_margins = {0, 0, 0, 0};
    ::DwmExtendFrameIntoClientArea(hwnd, &reset_margins);
    return false;
  }

  const DWORD none_backdrop = kBackdropNone;
  ::DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, &none_backdrop,
                          sizeof(none_backdrop));
  const MARGINS reset_margins = {0, 0, 0, 0};
  ::DwmExtendFrameIntoClientArea(hwnd, &reset_margins);
  ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_NOACTIVATE | SWP_FRAMECHANGED);
  return true;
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
