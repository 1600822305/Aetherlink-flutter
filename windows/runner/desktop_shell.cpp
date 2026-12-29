#include "desktop_shell.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <windowsx.h>

#include "desktop_preferences.h"
#include "resource.h"

namespace {

constexpr UINT kTrayMessage = WM_APP + 2;
constexpr UINT kShow = 1;
constexpr UINT kSettings = 2;
constexpr UINT kExit = 3;
constexpr UINT_PTR kSaveTimer = 0x41454C;

NOTIFYICONDATA TrayIcon(HWND window) {
  NOTIFYICONDATA data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = IDI_APP_ICON;
  return data;
}

}  // namespace

void DesktopShell::Attach(HWND window, flutter::BinaryMessenger* messenger) {
  window_ = window;
  close_to_tray_ = desktop::CloseToTray();
  channel_ = std::make_unique<flutter::MethodChannel<>>(
      messenger, "aetherlink/windows_desktop",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    using Value = flutter::EncodableValue;
    const auto& method = call.method_name();
    if (method == "setActivity") {
      const auto* counts = std::get_if<std::vector<int32_t>>(call.arguments());
      if (!counts || counts->size() != 3) {
        result->Error("invalid_activity", "Expected three counts");
        return;
      }
      std::wstring text;
      const wchar_t* labels[] = {L"聊天生成中", L"智能体运行中", L"待审批"};
      for (size_t i = 0; i < counts->size(); ++i) {
        if ((*counts)[i] <= 0) continue;
        if (!text.empty()) text += L" · ";
        text += labels[i];
        text += L" " + std::to_wstring((*counts)[i]);
      }
      activity_ = text;
      if (ready_) UpdateTray();
      result->Success();
      return;
    }
    if (method == "setCloseToTray" || method == "setLaunchAtLogin") {
      const bool* enabled = std::get_if<bool>(call.arguments());
      if (!enabled) {
        result->Error("invalid_value", "Expected a boolean");
        return;
      }
      if (method == "setCloseToTray") {
        if (*enabled && !UpdateTray()) {
          result->Error("no_tray", "系统托盘暂时不可用");
          return;
        }
        if (!desktop::SetCloseToTray(*enabled)) {
          result->Error("preferences", "无法保存关闭窗口的设置");
          return;
        }
        close_to_tray_ = *enabled;
      } else if (!desktop::SetLaunchAtLogin(*enabled)) {
        result->Error("startup", "无法更新启动项，请检查程序路径和系统权限");
        return;
      }
    } else if (method != "getSettings") {
      result->NotImplemented();
      return;
    }
    result->Success(Value(flutter::EncodableMap{
        {Value("closeToTray"), Value(close_to_tray_)},
        {Value("launchAtLogin"), Value(desktop::LaunchAtLogin())},
    }));
  });
}

void DesktopShell::FirstFrame(bool maximized) {
  ready_ = true;
  ShowWindow(window_, maximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  UpdateTray();
}

void DesktopShell::Detach() {
  if (!window_) return;
  ready_ = false;
  KillTimer(window_, kSaveTimer);
  if (tray_added_) {
    auto data = TrayIcon(window_);
    Shell_NotifyIcon(NIM_DELETE, &data);
    tray_added_ = false;
  }
  channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
  window_ = nullptr;
}

bool DesktopShell::UpdateTray() {
  auto data = TrayIcon(window_);
  data.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayMessage;
  data.hIcon =
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  const auto tip =
      activity_.empty() ? L"AetherLink" : L"AetherLink\n" + activity_;
  wcsncpy_s(data.szTip, tip.c_str(), _TRUNCATE);
  if (tray_added_ && Shell_NotifyIcon(NIM_MODIFY, &data)) return true;
  tray_added_ = Shell_NotifyIcon(NIM_ADD, &data) != FALSE;
  if (tray_added_) {
    data.uVersion = NOTIFYICON_VERSION_4;
    modern_tray_ = Shell_NotifyIcon(NIM_SETVERSION, &data) != FALSE;
  } else if (ready_ && !IsWindowVisible(window_)) {
    // Explorer 重启后若无法重建托盘，不能留下无法唤回的隐藏窗口。
    Restore();
  }
  return tray_added_;
}

void DesktopShell::Restore() {
  if (!ready_) return;
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  if (!MonitorFromWindow(window_, MONITOR_DEFAULTTONULL)) {
    const RECT bounds = desktop::LoadWindow().bounds;
    SetWindowPos(window_, nullptr, bounds.left, bounds.top,
                 bounds.right - bounds.left, bounds.bottom - bounds.top,
                 SWP_NOZORDER | SWP_NOACTIVATE);
  }
  SetForegroundWindow(window_);
}

bool DesktopShell::ConfirmExit() {
  if (prompting_) return false;
  if (activity_.empty()) return true;
  prompting_ = true;
  Restore();
  const std::wstring message =
      activity_ + L"\n\n退出将中断当前任务，确定退出吗？";
  const int choice = MessageBox(window_, message.c_str(), L"退出 AetherLink",
                                MB_YESNO | MB_DEFBUTTON2 | MB_ICONWARNING);
  prompting_ = false;
  return choice == IDYES;
}

void DesktopShell::ShowMenu(POINT position) {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenu(menu, MF_STRING, kShow, L"显示主窗口");
  SetMenuDefaultItem(menu, kShow, FALSE);
  AppendMenu(menu, MF_STRING | MF_GRAYED, 0,
             activity_.empty() ? L"暂无运行中的任务" : activity_.c_str());
  AppendMenu(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenu(menu, MF_STRING, kSettings, L"桌面设置");
  AppendMenu(menu, MF_STRING, kExit, L"退出 AetherLink");
  if (position.x == -1 && position.y == -1) GetCursorPos(&position);
  SetForegroundWindow(window_);
  const int command =
      TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY,
                     position.x, position.y, 0, window_, nullptr);
  DestroyMenu(menu);
  if (!window_) return;
  PostMessage(window_, WM_NULL, 0, 0);
  if (command == kShow || command == kSettings) {
    Restore();
    if (command == kSettings) channel_->InvokeMethod("openSettings", nullptr);
  } else if (command == kExit && ConfirmExit()) {
    exiting_ = true;
    PostMessage(window_, WM_CLOSE, 0, 0);
  }
}

bool DesktopShell::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  if (!ready_) return false;
  if (message == taskbar_created_ && taskbar_created_ != 0) {
    UpdateTray();
    return true;
  }
  switch (message) {
    case kActivate:
      Restore();
      return true;
    case kTrayMessage:
      switch (LOWORD(lparam)) {
        case NIN_SELECT:
        case NIN_KEYSELECT:
        case NIN_BALLOONUSERCLICK:
          Restore();
          break;
        case WM_LBUTTONUP:
          if (!modern_tray_) Restore();
          break;
        case WM_CONTEXTMENU:
          ShowMenu({GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam)});
          break;
        case WM_RBUTTONUP:
          if (!modern_tray_) ShowMenu({-1, -1});
          break;
      }
      return true;
    case WM_CLOSE:
      desktop::SaveWindow(window_);
      if (exiting_) break;
      if (close_to_tray_ && UpdateTray()) {
        ShowWindow(window_, SW_HIDE);
        if (!notified_) {
          auto data = TrayIcon(window_);
          data.uFlags = NIF_INFO;
          wcscpy_s(data.szInfoTitle, L"AetherLink 已最小化到托盘");
          wcscpy_s(data.szInfo,
                   L"点击托盘图标恢复窗口，右键可退出或更改桌面设置。");
          notified_ = Shell_NotifyIcon(NIM_MODIFY, &data) != FALSE;
        }
        return true;
      }
      if (!ConfirmExit()) return true;
      exiting_ = true;
      break;
    case WM_SYSCOMMAND:
      if ((wparam & 0xFFF0) == SC_MINIMIZE) desktop::SaveWindow(window_);
      break;
    case WM_MOVE:
    case WM_SIZE:
      if (!IsIconic(window_)) SetTimer(window_, kSaveTimer, 350, nullptr);
      break;
    case WM_TIMER:
      if (wparam != kSaveTimer) break;
      KillTimer(window_, kSaveTimer);
      desktop::SaveWindow(window_);
      return true;
    case WM_EXITSIZEMOVE:
    case WM_QUERYENDSESSION:
    case WM_DESTROY:
      KillTimer(window_, kSaveTimer);
      desktop::SaveWindow(window_);
      break;
  }
  return false;
}
