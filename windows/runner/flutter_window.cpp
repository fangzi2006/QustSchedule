#include "flutter_window.h"

#include <flutter_windows.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kInitFlutterMessage = WM_APP + 1;
constexpr UINT_PTR kRevealFallbackTimerId = 1;
constexpr UINT kRevealFallbackTimeoutMs = 1500;
constexpr int kSplashIconLogicalSize = 72;
constexpr int kFallbackSurfaceWidth = 1280;
constexpr int kFallbackSurfaceHeight = 720;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  ResetSplashIcon();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  // Show the top-level window immediately with the app canvas color (#F6F7F9)
  // and centered app icon before engine/GPU startup so double-clicking feels
  // instantaneous. Defer heavy Flutter engine creation to the first message
  // loop tick so Win32 finishes painting the window frame without stalling.
  Show();
  UpdateWindow(GetHandle());
  PostMessage(GetHandle(), kInitFlutterMessage, 0, 0);

  return true;
}

void FlutterWindow::InitializeFlutter() {
  HWND hwnd = GetHandle();
  if (flutter_initialized_ || hwnd == nullptr) {
    return;
  }
  flutter_initialized_ = true;

  RECT frame = GetClientArea();
  int width = frame.right - frame.left;
  int height = frame.bottom - frame.top;
  if (width <= 0 || height <= 0) {
    // Guard against minimized startup where the client area is 0x0.
    width = kFallbackSurfaceWidth;
    height = kFallbackSurfaceHeight;
  }

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ =
      std::make_unique<flutter::FlutterViewController>(width, height, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    Destroy();
    return;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow(), false);

  // Safety fallback in case a driver delays or drops the first-frame callback
  // while the child surface is hidden, preventing a stuck splash canvas.
  SetTimer(hwnd, kRevealFallbackTimerId, kRevealFallbackTimeoutMs, nullptr);

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    this->RevealFlutterView();
  });

  // Flutter can complete the first frame before the callback is registered.
  // Force a redraw so the callback fires promptly; no-op if a frame is pending.
  flutter_controller_->ForceRedraw();
}

void FlutterWindow::RevealFlutterView() {
  HWND hwnd = GetHandle();
  if (flutter_revealed_ || hwnd == nullptr) {
    return;
  }
  flutter_revealed_ = true;
  KillTimer(hwnd, kRevealFallbackTimerId);
  RevealChildContent();
  ResetSplashIcon();
}

void FlutterWindow::PaintSplash(HWND hwnd) {
  PAINTSTRUCT ps;
  HDC hdc = BeginPaint(hwnd, &ps);
  if (hdc == nullptr) {
    return;
  }

  RECT client = GetClientArea();
  const int width = client.right - client.left;
  const int height = client.bottom - client.top;
  if (width > 0 && height > 0) {
    HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    const int desired_size = std::max(
        32, static_cast<int>(kSplashIconLogicalSize * (dpi / 96.0)));
    if (splash_icon_ == nullptr || splash_icon_size_ != desired_size) {
      ResetSplashIcon();
      splash_icon_ = static_cast<HICON>(LoadImageW(
          GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
          desired_size, desired_size, LR_DEFAULTCOLOR));
      splash_icon_size_ = desired_size;
    }
    if (splash_icon_ != nullptr) {
      const int x = (width - splash_icon_size_) / 2;
      const int y = (height - splash_icon_size_) / 2;
      DrawIconEx(hdc, x, y, splash_icon_, splash_icon_size_, splash_icon_size_,
                 0, nullptr, DI_NORMAL);
    }
  }

  EndPaint(hwnd, &ps);
}

void FlutterWindow::ResetSplashIcon() {
  if (splash_icon_ != nullptr) {
    DestroyIcon(splash_icon_);
    splash_icon_ = nullptr;
  }
  splash_icon_size_ = 0;
}

void FlutterWindow::OnDestroy() {
  if (HWND hwnd = GetHandle(); hwnd != nullptr) {
    KillTimer(hwnd, kRevealFallbackTimerId);
  }
  ResetSplashIcon();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  flutter_initialized_ = false;
  flutter_revealed_ = false;

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kInitFlutterMessage) {
    InitializeFlutter();
    return 0;
  }

  if (message == WM_TIMER && wparam == kRevealFallbackTimerId) {
    RevealFlutterView();
    return 0;
  }

  if (message == WM_PAINT && !flutter_revealed_) {
    PaintSplash(hwnd);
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
      KillTimer(hwnd, kRevealFallbackTimerId);
      break;
    case WM_DPICHANGED:
      if (!flutter_revealed_) {
        ResetSplashIcon();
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
