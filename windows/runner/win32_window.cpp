#include "win32_window.h"

#include <algorithm>
#include <cmath>
#include <dwmapi.h>
#include <flutter_windows.h>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif
#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif
#ifndef DWMWA_TEXT_COLOR
#define DWMWA_TEXT_COLOR 36
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// 可缩放窗口：保留标题栏、系统菜单与最小化，允许拖动四条边（WS_THICKFRAME），
/// 但不给最大化按钮 —— 最大尺寸就是创建时的 1×，再放大没有意义。
/// 宽高比与缩放范围由 WM_SIZING / WM_GETMINMAXINFO 统一约束。
constexpr DWORD kWindowStyle =
    WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX | WS_THICKFRAME | WS_CLIPCHILDREN | WS_CLIPSIBLINGS;

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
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
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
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
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  // size 是客户区逻辑像素：先换算成物理像素，屏幕装不下时按比例缩小，
  // 再让下面 AdjustWindowRectEx 补上标题栏，保证 Flutter 拿到的客户区就是设计尺寸。
  double client_width = Scale(size.width, scale_factor);
  double client_height = Scale(size.height, scale_factor);
  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(monitor_info);
  if (GetMonitorInfo(monitor, &monitor_info)) {
    const double work_width =
        monitor_info.rcWork.right - monitor_info.rcWork.left;
    const double work_height =
        monitor_info.rcWork.bottom - monitor_info.rcWork.top;
    // 留一点边距，避免窗口贴着任务栏或屏幕边缘。
    const double factor =
        std::min({1.0, (work_width - 48 * scale_factor) / client_width,
                  (work_height - 48 * scale_factor) / client_height});
    if (factor < 1.0) {
      client_width *= factor;
      client_height *= factor;
    }
  }

  const LONG client_w = static_cast<LONG>(std::lround(client_width));
  const LONG client_h = static_cast<LONG>(std::lround(client_height));

  // 这次算出来的客户区就是 1×（用户最多能放到这么大），最小是它的一半。
  base_logical_size_ =
      SIZE{static_cast<LONG>(size.width), static_cast<LONG>(size.height)};
  base_client_size_ = SIZE{client_w, client_h};
  RECT frame = {0, 0, client_w, client_h};
  AdjustWindowRectEx(&frame, kWindowStyle, FALSE, 0);
  frame_extra_ = SIZE{(frame.right - frame.left) - client_w,
                      (frame.bottom - frame.top) - client_h};
  UpdateSizeConstraints();

  HWND window = CreateWindow(
      window_class, title.c_str(), kWindowStyle,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      max_window_size_.cx, max_window_size_.cy,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_, SW_SHOWNORMAL);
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
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_GETMINMAXINFO: {
      // 缩放范围锁死在 [1/2, 1×]：拖边框、系统“最大化”都跳不出去。
      auto info = reinterpret_cast<MINMAXINFO*>(lparam);
      info->ptMinTrackSize.x = static_cast<LONG>(min_window_size_.cx);
      info->ptMinTrackSize.y = static_cast<LONG>(min_window_size_.cy);
      info->ptMaxTrackSize.x = static_cast<LONG>(max_window_size_.cx);
      info->ptMaxTrackSize.y = static_cast<LONG>(max_window_size_.cy);
      info->ptMaxSize.x = static_cast<LONG>(max_window_size_.cx);
      info->ptMaxSize.y = static_cast<LONG>(max_window_size_.cy);
      return 0;
    }

    case WM_SIZING: {
      // 每次拖拽都按比例修正矩形，返回 TRUE 表示用我们改过的矩形。
      ApplySizingRect(reinterpret_cast<RECT*>(lparam), wparam);
      return TRUE;
    }

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newX = newRectSize->left;
      LONG newY = newRectSize->top;

      // 换显示器后 1× 的物理尺寸变了：按新 DPI 重算基准与约束，
      // 并保持用户当前的缩放比例（夹在 1/2 与 1× 之间）。
      RECT client_rect{};
      GetClientRect(hwnd, &client_rect);
      const double current_scale =
          base_client_size_.cx > 0
              ? static_cast<double>(client_rect.right) / base_client_size_.cx
              : 1.0;
      const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
      const double new_scale = dpi / 96.0;
      base_client_size_ = SIZE{
          Scale(static_cast<int>(base_logical_size_.cx), new_scale),
          Scale(static_cast<int>(base_logical_size_.cy), new_scale)};
      UpdateSizeConstraints();

      const double scale = std::clamp(current_scale, 0.5, 1.0);
      RECT frame = {0, 0,
                    static_cast<LONG>(std::lround(base_client_size_.cx * scale)),
                    static_cast<LONG>(std::lround(base_client_size_.cy * scale))};
      AdjustWindowRectEx(&frame, kWindowStyle, FALSE, 0);
      SetWindowPos(hwnd, nullptr, newX, newY, frame.right - frame.left,
                   frame.bottom - frame.top, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
    case WM_SETTINGCHANGE:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::UpdateSizeConstraints() {
  const LONG client_w = static_cast<LONG>(base_client_size_.cx);
  const LONG client_h = static_cast<LONG>(base_client_size_.cy);
  if (client_w <= 0 || client_h <= 0) {
    return;
  }
  // 最小宽度取一半，高度按宽高比换算 —— 和 WM_SIZING 里的算法保持一致，
  // 否则最小跟踪尺寸与实际能得到的最小窗口会差一两个像素，拖到极限时会抖。
  const LONG min_client_w = std::max<LONG>(1, client_w / 2);
  const LONG min_client_h =
      std::max<LONG>(1, static_cast<LONG>(std::lround(
                            min_client_w * static_cast<double>(client_h) / client_w)));

  auto outer_size = [](LONG width, LONG height) {
    RECT rect = {0, 0, width, height};
    AdjustWindowRectEx(&rect, kWindowStyle, FALSE, 0);
    return SIZE{rect.right - rect.left, rect.bottom - rect.top};
  };
  min_window_size_ = outer_size(min_client_w, min_client_h);
  max_window_size_ = outer_size(client_w, client_h);
}

void Win32Window::ApplySizingRect(RECT* rect, WPARAM edge) const {
  const LONG frame_w = static_cast<LONG>(frame_extra_.cx);
  const LONG frame_h = static_cast<LONG>(frame_extra_.cy);
  const LONG base_w = static_cast<LONG>(base_client_size_.cx);
  const LONG base_h = static_cast<LONG>(base_client_size_.cy);
  if (base_w <= 0 || base_h <= 0) {
    return;
  }

  const LONG outer_w = rect->right - rect->left;
  const LONG outer_h = rect->bottom - rect->top;
  LONG client_w = std::max<LONG>(1, outer_w - frame_w);
  const LONG client_h = std::max<LONG>(1, outer_h - frame_h);

  // 拖上下边时高度是主动量，其余（左右边、四角）都用宽度推高度。
  if (edge == WMSZ_TOP || edge == WMSZ_BOTTOM) {
    client_w = static_cast<LONG>(
        std::lround(client_h * static_cast<double>(base_w) / base_h));
  }
  const LONG min_w = std::max<LONG>(1, base_w / 2);
  client_w = std::clamp(client_w, min_w, base_w);
  const LONG new_client_h = static_cast<LONG>(
      std::lround(client_w * static_cast<double>(base_h) / base_w));
  const LONG new_outer_w = client_w + frame_w;
  const LONG new_outer_h = new_client_h + frame_h;

  // 固定住不动的边，移动被拖的那条边；上下边拖动时横向居中、左右边拖动时纵向居中。
  switch (edge) {
    case WMSZ_LEFT:
    case WMSZ_TOPLEFT:
    case WMSZ_BOTTOMLEFT:
      rect->left = rect->right - new_outer_w;
      break;
    case WMSZ_RIGHT:
    case WMSZ_TOPRIGHT:
    case WMSZ_BOTTOMRIGHT:
      rect->right = rect->left + new_outer_w;
      break;
    default: {
      const LONG left = rect->left + (outer_w - new_outer_w) / 2;
      rect->left = left;
      rect->right = left + new_outer_w;
      break;
    }
  }
  switch (edge) {
    case WMSZ_TOP:
    case WMSZ_TOPLEFT:
    case WMSZ_TOPRIGHT:
      rect->top = rect->bottom - new_outer_h;
      break;
    case WMSZ_BOTTOM:
    case WMSZ_BOTTOMLEFT:
    case WMSZ_BOTTOMRIGHT:
      rect->bottom = rect->top + new_outer_h;
      break;
    default: {
      const LONG top = rect->top + (outer_h - new_outer_h) / 2;
      rect->top = top;
      rect->bottom = top + new_outer_h;
      break;
    }
  }
}

void Win32Window::Destroy() {
  OnDestroy();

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

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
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

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    const BOOL dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark_mode,
                          sizeof(dark_mode));

    // Flutter 的页面底色定义在 lib/ui/theme.dart：深色 #1E1E1E，浅色 #F2F2F7。
    // 标题栏和细边框用同一个颜色，窗口看起来就是一整块连续背景。
    const COLORREF caption_color =
        dark_mode ? RGB(0x1E, 0x1E, 0x1E) : RGB(0xF2, 0xF2, 0xF7);
    const COLORREF text_color =
        dark_mode ? RGB(0xFF, 0xFF, 0xFF) : RGB(0x00, 0x00, 0x00);
    DwmSetWindowAttribute(window, DWMWA_CAPTION_COLOR, &caption_color,
                          sizeof(caption_color));
    DwmSetWindowAttribute(window, DWMWA_TEXT_COLOR, &text_color,
                          sizeof(text_color));
    DwmSetWindowAttribute(window, DWMWA_BORDER_COLOR, &caption_color,
                          sizeof(caption_color));
  }
}
