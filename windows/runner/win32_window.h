#ifndef RUNNER_WIN32_WINDOW_H_
#define RUNNER_WIN32_WINDOW_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

// A class abstraction for a high DPI-aware Win32 Window. Intended to be
// inherited from by classes that wish to specialize with custom
// rendering and input handling
class Win32Window {
 public:
  struct Point {
    int x;
    int y;
    Point(int x, int y) : x(x), y(y) {}
  };

  struct Size {
    unsigned int width;
    unsigned int height;
    Size(unsigned int width, unsigned int height)
        : width(width), height(height) {}
  };

  Win32Window();
  virtual ~Win32Window();

  // Creates a win32 window with |title| centered in the work area of the
  // active monitor (under the cursor, falling back to the primary monitor).
  // |size| is in logical pixels scaled by the target monitor DPI and clamped
  // to the monitor work area so the window never overflows off-screen.
  // |show_command| records the initial ShowWindow command (typically from
  // wWinMain) used by |Show()|. The window remains invisible until |Show| is
  // called. Returns true if the window was created successfully.
  bool Create(const std::wstring& title,
              const Size& size,
              int show_command = SW_SHOWNORMAL);

  // Show the current window using the initial |show_command| passed to
  // |Create|. Returns true if the window was previously visible.
  bool Show();

  // Show the current window with an explicit Win32 |show_command|.
  bool Show(int show_command);

  // Release OS resources associated with window.
  void Destroy();

  // Inserts |content| into the window tree.
  void SetChildContent(HWND content);

  // Returns the backing Window handle to enable clients to set icon and other
  // window properties. Returns nullptr if the window has been destroyed.
  HWND GetHandle();

  // If true, closing this window will quit the application.
  void SetQuitOnClose(bool quit_on_close);

  // Returns true when the initial ShowWindow command requests a minimized
  // window (e.g., shortcut configured to start minimized).
  bool IsInitialShowMinimized() const;

  // Return a RECT representing the bounds of the current client area.
  RECT GetClientArea();

  // Updates the Win32 title bar light/dark appearance and whether OS theme
  // change broadcasts should continue overriding it.
  void SetTitleBarTheme(bool dark, bool follow_system);

 protected:
  // Processes and route salient window messages for mouse handling,
  // size change and DPI. Delegates handling of these to member overloads that
  // inheriting classes can handle.
  virtual LRESULT MessageHandler(HWND window,
                                 UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept;

  // Called when CreateAndShow is called, allowing subclass window-related
  // setup. Subclasses should return false if setup fails.
  virtual bool OnCreate();

  // Called when Destroy is called.
  virtual void OnDestroy();

 private:
  friend class WindowClassRegistrar;

  // OS callback called by message pump. Handles the WM_NCCREATE message which
  // is passed when the non-client area is being created and enables automatic
  // non-client DPI scaling so that the non-client area automatically
  // responds to changes in DPI. All other messages are handled by
  // MessageHandler.
  static LRESULT CALLBACK WndProc(HWND const window,
                                  UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) noexcept;

  // Retrieves a class instance pointer for |window|
  static Win32Window* GetThisFromHandle(HWND const window) noexcept;

  // Reads HKCU Personalize\AppsUseLightTheme (defaults to light if absent).
  static bool QuerySystemUsesDarkTheme();

  // Apply light (#F6F7F9) or dark (#0F1116) title bar appearance while
  // respecting Windows High Contrast themes for accessibility.
  static void ApplyTitleBarTheme(HWND const window, bool dark);

  bool quit_on_close_ = false;
  int initial_show_command_ = SW_SHOWNORMAL;
  bool use_dark_title_bar_ = false;
  bool follow_system_theme_ = true;
  HBRUSH light_bg_brush_ = nullptr;
  HBRUSH dark_bg_brush_ = nullptr;

  // window handle for top level window.
  HWND window_handle_ = nullptr;

  // window handle for hosted content.
  HWND child_content_ = nullptr;
};

#endif  // RUNNER_WIN32_WINDOW_H_
