#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Safety fallback so a dropped SetNextFrameCallback on quirky GPU drivers
// can never leave the process hidden indefinitely.
constexpr UINT_PTR kShowFallbackTimerId = 1;
constexpr UINT kShowFallbackTimeoutMs = 2000;
constexpr int kFallbackSurfaceWidth = 1280;
constexpr int kFallbackSurfaceHeight = 720;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  if (callback_alive_) {
    *callback_alive_ = false;
  }
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();
  int width = frame.right - frame.left;
  int height = frame.bottom - frame.top;
  if (width <= 0 || height <= 0) {
    width = kFallbackSurfaceWidth;
    height = kFallbackSurfaceHeight;
  }

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ =
      std::make_unique<flutter::FlutterViewController>(width, height, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterWindowThemeChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  if (IsInitialShowMinimized()) {
    // Shortcut requested a minimized launch: show immediately in the taskbar
    // without waiting for a first frame.
    ShowWindowOnce();
    return true;
  }

  callback_alive_ = std::make_shared<bool>(true);
  const std::shared_ptr<bool> alive = callback_alive_;
  flutter_controller_->engine()->SetNextFrameCallback([this, alive]() {
    if (!*alive) {
      return;
    }
    this->ShowWindowOnce();
  });

  if (HWND hwnd = GetHandle(); hwnd != nullptr) {
    ::SetTimer(hwnd, kShowFallbackTimerId, kShowFallbackTimeoutMs, nullptr);
  }

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RegisterWindowThemeChannel() {
  if (!flutter_controller_ || !flutter_controller_->engine()) {
    return;
  }
  window_theme_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.fangzi.qustschedule/window_theme",
          &flutter::StandardMethodCodec::GetInstance());
  window_theme_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "setDarkMode") {
          result->NotImplemented();
          return;
        }
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (args == nullptr) {
          result->Error("INVALID_ARGS", "Expected map arguments.");
          return;
        }
        bool dark = false;
        bool follow_system = true;
        if (const auto it = args->find(flutter::EncodableValue("dark"));
            it != args->end()) {
          if (const auto* val = std::get_if<bool>(&it->second)) {
            dark = *val;
          }
        }
        if (const auto it = args->find(flutter::EncodableValue("followSystem"));
            it != args->end()) {
          if (const auto* val = std::get_if<bool>(&it->second)) {
            follow_system = *val;
          }
        }
        this->SetTitleBarTheme(dark, follow_system);
        result->Success();
      });
}

void FlutterWindow::ShowWindowOnce() {
  HWND hwnd = GetHandle();
  if (window_shown_ || hwnd == nullptr) {
    return;
  }
  window_shown_ = true;
  ::KillTimer(hwnd, kShowFallbackTimerId);
  Show();
}

void FlutterWindow::OnDestroy() {
  if (callback_alive_) {
    *callback_alive_ = false;
  }
  if (HWND hwnd = GetHandle(); hwnd != nullptr) {
    ::KillTimer(hwnd, kShowFallbackTimerId);
  }
  window_theme_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  window_shown_ = false;

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_TIMER && wparam == kShowFallbackTimerId) {
    ShowWindowOnce();
    return 0;
  }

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
    case WM_DESTROY:
      ::KillTimer(hwnd, kShowFallbackTimerId);
      break;
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
