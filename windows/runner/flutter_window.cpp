#include "flutter_window.h"

#include <flutter_windows.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kInitFlutterMessage = WM_APP + 1;
// Stage 1 (1500ms): silently nudge ForceRedraw without revealing an unrendered
// surface (avoids black-box flash on slow AV-scanned or HDD cold startups).
constexpr UINT_PTR kRevealNudgeTimerId = 1;
constexpr UINT kRevealNudgeTimeoutMs = 1500;
// Stage 2 (5000ms): last-resort safety reveal in case a driver drops
// SetNextFrameCallback permanently, preventing a stuck splash canvas.
constexpr UINT_PTR kRevealFallbackTimerId = 2;
constexpr UINT kRevealFallbackTimeoutMs = 5000;
constexpr int kSplashIconLogicalSize = 72;
constexpr int kFallbackSurfaceWidth = 1280;
constexpr int kFallbackSurfaceHeight = 720;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  if (callback_alive_) {
    *callback_alive_ = false;
  }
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

  callback_alive_ = std::make_shared<bool>(true);
  const std::shared_ptr<bool> alive = callback_alive_;
  flutter_controller_->engine()->SetNextFrameCallback([this, alive]() {
    if (!*alive) {
      return;
    }
    this->RevealFlutterView(/*triggered_by_fallback=*/false);
  });

  if (::IsIconic(hwnd)) {
    // Launched minimized: do not arm fallback reveal while client area is 0x0;
    // wait for the first frame or restore via WM_SIZE.
    pending_reveal_on_restore_ = true;
  } else {
    pending_reveal_on_restore_ = false;
    ArmRevealTimers(hwnd);
  }

  // Flutter can complete the first frame before the callback is registered.
  // Force a redraw so the callback fires promptly; no-op if a frame is pending.
  flutter_controller_->ForceRedraw();
}

void FlutterWindow::ArmRevealTimers(HWND hwnd) {
  if (hwnd == nullptr || flutter_revealed_) {
    return;
  }
  ::SetTimer(hwnd, kRevealNudgeTimerId, kRevealNudgeTimeoutMs, nullptr);
  ::SetTimer(hwnd, kRevealFallbackTimerId, kRevealFallbackTimeoutMs, nullptr);
}

void FlutterWindow::CancelRevealTimers(HWND hwnd) {
  if (hwnd == nullptr) {
    return;
  }
  ::KillTimer(hwnd, kRevealNudgeTimerId);
  ::KillTimer(hwnd, kRevealFallbackTimerId);
}

void FlutterWindow::RevealFlutterView(bool triggered_by_fallback) {
  HWND hwnd = GetHandle();
  if (flutter_revealed_ || hwnd == nullptr) {
    return;
  }
  flutter_revealed_ = true;
  pending_reveal_on_restore_ = false;
  CancelRevealTimers(hwnd);
  RevealChildContent();
  if (triggered_by_fallback && flutter_controller_) {
    flutter_controller_->ForceRedraw();
  }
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
  if (callback_alive_) {
    *callback_alive_ = false;
  }
  if (HWND hwnd = GetHandle(); hwnd != nullptr) {
    CancelRevealTimers(hwnd);
  }
  ResetSplashIcon();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  flutter_initialized_ = false;
  flutter_revealed_ = false;
  pending_reveal_on_restore_ = false;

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

  if (message == WM_TIMER && wparam == kRevealNudgeTimerId) {
    ::KillTimer(hwnd, kRevealNudgeTimerId);
    if (!flutter_revealed_) {
      if (::IsIconic(hwnd)) {
        CancelRevealTimers(hwnd);
        pending_reveal_on_restore_ = true;
      } else if (flutter_controller_) {
        // Nudge the engine for a frame without flashing an unrendered surface.
        flutter_controller_->ForceRedraw();
      }
    }
    return 0;
  }

  if (message == WM_TIMER && wparam == kRevealFallbackTimerId) {
    CancelRevealTimers(hwnd);
    if (!flutter_revealed_) {
      if (::IsIconic(hwnd)) {
        pending_reveal_on_restore_ = true;
      } else {
        RevealFlutterView(/*triggered_by_fallback=*/true);
      }
    }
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

  if (message == WM_SIZE) {
    const LRESULT result =
        Win32Window::MessageHandler(hwnd, message, wparam, lparam);
    if (wparam != SIZE_MINIMIZED && flutter_initialized_ &&
        !flutter_revealed_ && pending_reveal_on_restore_) {
      const int width = LOWORD(lparam);
      const int height = HIWORD(lparam);
      if (width > 0 && height > 0) {
        pending_reveal_on_restore_ = false;
        ArmRevealTimers(hwnd);
        if (flutter_controller_) {
          flutter_controller_->ForceRedraw();
        }
      }
    }
    return result;
  }

  switch (message) {
    case WM_DESTROY:
      CancelRevealTimers(hwnd);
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
