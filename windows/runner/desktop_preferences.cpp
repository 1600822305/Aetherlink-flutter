#include "desktop_preferences.h"

#include <flutter_windows.h>

#include <algorithm>
#include <string>

namespace desktop {
namespace {

constexpr wchar_t kPreferences[] = L"Software\\AetherLink\\Desktop";
constexpr wchar_t kPlacement[] = L"WindowPlacementV1";
constexpr wchar_t kRunKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kStartupName[] = L"AetherLink";

struct SavedWindow {
  wchar_t device[CCHDEVICENAME];
  LONG x;
  LONG y;
  LONG width;
  LONG height;
  UINT dpi;
  DWORD maximized;
};

struct MonitorSearch {
  const wchar_t* device;
  HMONITOR match;
};

BOOL CALLBACK FindDisplay(HMONITOR monitor, HDC, LPRECT, LPARAM data) {
  auto* search = reinterpret_cast<MonitorSearch*>(data);
  MONITORINFOEX info{};
  info.cbSize = sizeof(info);
  if (GetMonitorInfo(monitor, &info) &&
      lstrcmpi(info.szDevice, search->device) == 0) {
    search->match = monitor;
    return FALSE;
  }
  return TRUE;
}

std::wstring StartupCommand() {
  wchar_t path[MAX_PATH];
  const DWORD length = GetModuleFileName(nullptr, path, MAX_PATH);
  if (length == 0 || length > MAX_PATH - 2) return {};
  return L"\"" + std::wstring(path, length) + L"\"";
}

}  // namespace

InitialWindow LoadWindow() {
  SavedWindow saved{};
  DWORD bytes = sizeof(saved);
  const bool valid = RegGetValue(HKEY_CURRENT_USER, kPreferences, kPlacement,
                                 RRF_RT_REG_BINARY, nullptr, &saved,
                                 &bytes) == ERROR_SUCCESS &&
                     bytes == sizeof(saved) &&
                     saved.device[CCHDEVICENAME - 1] == 0 && saved.dpi >= 48 &&
                     saved.dpi <= 960 && saved.width > 0 && saved.height > 0 &&
                     saved.width <= 100000 && saved.height <= 100000;
  MonitorSearch search{saved.device, nullptr};
  if (valid) {
    EnumDisplayMonitors(nullptr, nullptr, FindDisplay,
                        reinterpret_cast<LPARAM>(&search));
  }
  const HMONITOR monitor =
      search.match ? search.match
                   : MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfo(monitor, &info)) return {{10, 10, 1290, 730}, false};

  const RECT& work = info.rcWork;
  const LONG available_width = work.right - work.left;
  const LONG available_height = work.bottom - work.top;
  const int dpi = static_cast<int>(FlutterDesktopGetDpiForMonitor(monitor));
  auto scale = [&](LONG value) -> LONG {
    return MulDiv(value, dpi, valid ? static_cast<int>(saved.dpi) : 96);
  };
  const LONG width = std::min(
      available_width, std::max(320L, scale(valid ? saved.width : 1280)));
  const LONG height = std::min(
      available_height, std::max(240L, scale(valid ? saved.height : 720)));
  const LONG x = work.left + (search.match ? std::clamp(scale(saved.x), 0L,
                                                        available_width - width)
                                           : (available_width - width) / 2);
  const LONG y =
      work.top +
      (search.match ? std::clamp(scale(saved.y), 0L, available_height - height)
                    : (available_height - height) / 2);
  return {{x, y, x + width, y + height}, valid && saved.maximized != 0};
}

void SaveWindow(HWND window) {
  if (IsIconic(window) || !IsWindowVisible(window)) return;
  const HMONITOR monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  MONITORINFOEX info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfo(monitor, &info)) return;
  SavedWindow saved{};
  wcscpy_s(saved.device, info.szDevice);
  saved.dpi = FlutterDesktopGetDpiForMonitor(monitor);
  RECT bounds{};
  if (IsZoomed(window)) {
    WINDOWPLACEMENT placement{};
    placement.length = sizeof(placement);
    if (!GetWindowPlacement(window, &placement)) return;
    // rcNormalPosition 是工作区坐标，避免左侧或顶部任务栏令窗口逐次偏移。
    bounds = placement.rcNormalPosition;
    saved.x = bounds.left - info.rcMonitor.left;
    saved.y = bounds.top - info.rcMonitor.top;
    saved.maximized = 1;
  } else {
    if (!GetWindowRect(window, &bounds)) return;
    saved.x = bounds.left - info.rcWork.left;
    saved.y = bounds.top - info.rcWork.top;
  }
  saved.width = bounds.right - bounds.left;
  saved.height = bounds.bottom - bounds.top;
  if (saved.width <= 0 || saved.height <= 0) return;
  RegSetKeyValue(HKEY_CURRENT_USER, kPreferences, kPlacement, REG_BINARY,
                 &saved, sizeof(saved));
}

bool CloseToTray() {
  DWORD value = 1;
  DWORD bytes = sizeof(value);
  return RegGetValue(HKEY_CURRENT_USER, kPreferences, L"CloseToTray",
                     RRF_RT_REG_DWORD, nullptr, &value,
                     &bytes) != ERROR_SUCCESS ||
         value != 0;
}

bool SetCloseToTray(bool enabled) {
  const DWORD value = enabled ? 1 : 0;
  return RegSetKeyValue(HKEY_CURRENT_USER, kPreferences, L"CloseToTray",
                        REG_DWORD, &value, sizeof(value)) == ERROR_SUCCESS;
}

bool LaunchAtLogin() {
  wchar_t value[MAX_PATH + 1]{};
  DWORD bytes = sizeof(value);
  return RegGetValue(HKEY_CURRENT_USER, kRunKey, kStartupName, RRF_RT_REG_SZ,
                     nullptr, value, &bytes) == ERROR_SUCCESS &&
         value[0] != 0 && lstrcmpi(value, StartupCommand().c_str()) == 0;
}

bool SetLaunchAtLogin(bool enabled) {
  if (!enabled) {
    if (!LaunchAtLogin()) return true;
    const LSTATUS status =
        RegDeleteKeyValue(HKEY_CURRENT_USER, kRunKey, kStartupName);
    return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
  }
  const std::wstring command = StartupCommand();
  if (command.empty()) return false;
  return RegSetKeyValue(
             HKEY_CURRENT_USER, kRunKey, kStartupName, REG_SZ, command.c_str(),
             static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t))) ==
         ERROR_SUCCESS;
}

}  // namespace desktop
