#ifndef RUNNER_DESKTOP_SHELL_H_
#define RUNNER_DESKTOP_SHELL_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>

class DesktopShell {
 public:
  static constexpr UINT kActivate = WM_APP + 1;

  void Attach(HWND window, flutter::BinaryMessenger* messenger);
  void FirstFrame(bool maximized);
  void Detach();
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  bool UpdateTray();
  void ShowMenu(POINT position);
  void Restore();
  bool ConfirmExit();

  HWND window_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<>> channel_;
  const UINT taskbar_created_ = RegisterWindowMessage(L"TaskbarCreated");
  bool ready_ = false;
  bool tray_added_ = false;
  bool modern_tray_ = false;
  bool close_to_tray_ = true;
  bool exiting_ = false;
  bool prompting_ = false;
  bool notified_ = false;
  std::wstring activity_;
};

#endif  // RUNNER_DESKTOP_SHELL_H_
