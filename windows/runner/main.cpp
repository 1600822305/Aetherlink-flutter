#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <memory>

#include "desktop_preferences.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kWindowTitle[] = L"AetherLink";

bool ActivateExistingInstance(HANDLE mutex) {
  // 同时启动时，第一个进程可能已持有互斥量但尚未创建窗口。
  for (int attempt = 0; attempt < 100; ++attempt) {
    if (HWND existing = FindWindow(kWindowClassName, kWindowTitle)) {
      DWORD process = 0;
      GetWindowThreadProcessId(existing, &process);
      AllowSetForegroundWindow(process);
      if (PostMessage(existing, DesktopShell::kActivate, 0, 0)) return true;
    }
    if (WaitForSingleObject(mutex, 50) != WAIT_TIMEOUT) return false;
  }
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  HANDLE handle = CreateMutex(nullptr, TRUE, L"Local\\AetherLink.Desktop");
  const bool already_running = GetLastError() == ERROR_ALREADY_EXISTS;
  if (!handle) return EXIT_FAILURE;
  std::unique_ptr<void, decltype(&CloseHandle)> mutex(handle, CloseHandle);
  if (already_running && ActivateExistingInstance(handle)) return EXIT_SUCCESS;

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  const auto initial = desktop::LoadWindow();
  FlutterWindow window(project, initial.maximized);
  if (!window.Create(kWindowTitle, initial.bounds)) {
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  ReleaseMutex(handle);
  return EXIT_SUCCESS;
}
