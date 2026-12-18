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
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void InitializeFlutter();
  void ArmRevealTimers(HWND hwnd);
  void CancelRevealTimers(HWND hwnd);
  void RevealFlutterView(bool triggered_by_fallback);
  void PaintSplash(HWND hwnd);
  void ResetSplashIcon();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  bool flutter_initialized_ = false;
  bool flutter_revealed_ = false;
  bool pending_reveal_on_restore_ = false;
  std::shared_ptr<bool> callback_alive_ = std::make_shared<bool>(true);
  HICON splash_icon_ = nullptr;
  int splash_icon_size_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
