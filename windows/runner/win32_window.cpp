#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include <algorithm>

#include "resource.h"

namespace {

// Window attributes for light/dark frame and caption tinting.
// Redefined in case the developer's machine has a Windows SDK older than
// version 10.0.22000.0.
// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif
#ifndef DWMWA_COLOR_DEFAULT
#define DWMWA_COLOR_DEFAULT 0xFFFFFFFF
#endif

constexpr DWORD kDwmwaUseImmersiveDarkModeBefore20H1 = 19;
// Matches Flutter scaffoldBackgroundColor (#F6F7F9).
constexpr COLORREF kWindowCanvasColor = RGB(0xF6, 0xF7, 0xF9);

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scalar values to physical pixels.
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// Sanitizes wWinMain's show_command so legitimate shortcut modes (normal,
// maximized, minimized, no-activate) are honored while preventing an invisible
// SW_HIDE process with no tray icon.
int NormalizeShowCommand(int show_command) {
  switch (show_command) {
    case SW_SHOWNORMAL:
    case SW_SHOWMINIMIZED:
    case SW_SHOWMAXIMIZED:
    case SW_SHOWNOACTIVATE:
    case SW_SHOW:
    case SW_MINIMIZE:
    case SW_SHOWMINNOACTIVE:
    case SW_SHOWNA:
    case SW_RESTORE:
    case SW_SHOWDEFAULT:
      return show_command;
    default:
      return SW_SHOWNORMAL;
  }
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
  HBRUSH background_brush_ = nullptr;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    // Match Flutter scaffoldBackgroundColor (#F6F7F9) so the window shows a
    // clean canvas immediately while the engine and first frame initialize.
    background_brush_ = CreateSolidBrush(kWindowCanvasColor);
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = background_brush_;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  if (background_brush_ != nullptr) {
    DeleteObject(background_brush_);
    background_brush_ = nullptr;
  }
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Size& size,
                         int show_command) {
  Destroy();
  initial_show_command_ = NormalizeShowCommand(show_command);

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  POINT cursor_pos = {0, 0};
  HMONITOR monitor = nullptr;
  if (::GetCursorPos(&cursor_pos)) {
    monitor = ::MonitorFromPoint(cursor_pos, MONITOR_DEFAULTTONEAREST);
  }
  if (monitor == nullptr) {
    const POINT default_point = {0, 0};
    monitor = ::MonitorFromPoint(default_point, MONITOR_DEFAULTTOPRIMARY);
  }

  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const double scale_factor = dpi / 96.0;

  int window_width = Scale(static_cast<int>(size.width), scale_factor);
  int window_height = Scale(static_cast<int>(size.height), scale_factor);
  int x = CW_USEDEFAULT;
  int y = CW_USEDEFAULT;

  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(monitor_info);
  if (monitor != nullptr && ::GetMonitorInfoW(monitor, &monitor_info)) {
    const RECT& work = monitor_info.rcWork;
    const int work_width = work.right - work.left;
    const int work_height = work.bottom - work.top;
    if (work_width > 0 && work_height > 0) {
      window_width = std::min(window_width, work_width);
      window_height = std::min(window_height, work_height);
      x = work.left + (work_width - window_width) / 2;
      y = work.top + (work_height - window_height) / 2;
    }
  }

  HWND window = CreateWindow(window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
                             x, y, window_width, window_height, nullptr,
                             nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  ApplyLightTitleBar(window);

  return OnCreate();
}

bool Win32Window::Show() {
  return Show(initial_show_command_);
}

bool Win32Window::Show(int show_command) {
  return ::ShowWindow(window_handle_, NormalizeShowCommand(show_command)) !=
         FALSE;
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      window_handle_ = nullptr;
      child_content_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window; avoid repainting while hidden.
        const BOOL visible = IsWindowVisible(child_content_);
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, visible);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (LOWORD(wparam) != WA_INACTIVE && HIWORD(wparam) == 0 &&
          child_content_ != nullptr && IsWindowVisible(child_content_) &&
          !IsIconic(hwnd)) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_SETFOCUS:
      if (child_content_ != nullptr && IsWindowVisible(child_content_) &&
          !IsIconic(hwnd)) {
        SetFocus(child_content_);
      }
      return 0;

    // Prevent the window from being resized smaller than a usable minimum,
    // so the schedule layout can't be squashed into an unusably thin/tiny box.
    case WM_GETMINMAXINFO: {
      MINMAXINFO* info = reinterpret_cast<MINMAXINFO*>(lparam);
      UINT dpi = FlutterDesktopGetDpiForMonitor(
          MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
      double scale_factor = dpi / 96.0;
      info->ptMinTrackSize.x = static_cast<LONG>(360 * scale_factor);
      info->ptMinTrackSize.y = static_cast<LONG>(520 * scale_factor);
      return 0;
    }

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      ApplyLightTitleBar(hwnd);
      return 0;

    case WM_THEMECHANGED:
      ApplyLightTitleBar(hwnd);
      break;
  }

  return DefWindowProc(hwnd, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();
  child_content_ = nullptr;

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content, bool show_immediately) {
  child_content_ = content;
  if (!show_immediately) {
    ShowWindow(content, SW_HIDE);
  }
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, show_immediately);

  if (show_immediately) {
    SetFocus(child_content_);
  }
}

void Win32Window::RevealChildContent() {
  if (child_content_ == nullptr || window_handle_ == nullptr) {
    return;
  }
  RECT frame = GetClientArea();
  const int width = frame.right - frame.left;
  const int height = frame.bottom - frame.top;
  if (width > 0 && height > 0) {
    MoveWindow(child_content_, frame.left, frame.top, width, height, FALSE);
  }
  if (!IsWindowVisible(child_content_)) {
    ShowWindow(child_content_, SW_SHOW);
    UpdateWindow(child_content_);
  }
  if (!IsIconic(window_handle_) && GetForegroundWindow() == window_handle_) {
    SetFocus(child_content_);
  }
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::ApplyLightTitleBar(HWND const window) {
  if (window == nullptr) {
    return;
  }

  HIGHCONTRASTW high_contrast{};
  high_contrast.cbSize = sizeof(high_contrast);
  if (::SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(high_contrast),
                              &high_contrast, 0) &&
      (high_contrast.dwFlags & HCF_HIGHCONTRASTON) != 0) {
    // Respect Windows High Contrast themes and restore default caption color.
    const COLORREF default_caption = DWMWA_COLOR_DEFAULT;
    ::DwmSetWindowAttribute(window, DWMWA_CAPTION_COLOR, &default_caption,
                            sizeof(default_caption));
    return;
  }

  // Q7=A: Lock the title bar to light mode matching #F6F7F9 page canvas so
  // dark system themes never create a dark-bar / light-page split.
  const BOOL enable_dark_mode = FALSE;
  if (FAILED(::DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                                     &enable_dark_mode,
                                     sizeof(enable_dark_mode)))) {
    ::DwmSetWindowAttribute(window, kDwmwaUseImmersiveDarkModeBefore20H1,
                            &enable_dark_mode, sizeof(enable_dark_mode));
  }

  // On Windows 11 (22000+), also tint the caption to #F6F7F9 so the title bar
  // blends seamlessly into the app canvas (harmless no-op on Windows 10).
  const COLORREF caption_color = kWindowCanvasColor;
  ::DwmSetWindowAttribute(window, DWMWA_CAPTION_COLOR, &caption_color,
                          sizeof(caption_color));
}
