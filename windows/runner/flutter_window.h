#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  // When |start_hidden| is true, the window stays hidden after the first frame
  // (used for autostart --minimized launches).
  explicit FlutterWindow(const flutter::DartProject& project,
                         bool start_hidden = false);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // Whether to keep the window hidden on the first frame (--minimized).
  bool start_hidden_ = false;

  // Failsafe timer that reveals the window if Dart startup stalls before
  // DesktopWindowService.applyRestoredGeometry invokes show().
  static constexpr UINT_PTR kStartupShowFallbackTimerId = 1;
  static constexpr UINT kStartupShowFallbackMs = 6000;
  bool fallback_timer_armed_ = false;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
