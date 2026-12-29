#ifndef RUNNER_DESKTOP_PREFERENCES_H_
#define RUNNER_DESKTOP_PREFERENCES_H_

#include <windows.h>

namespace desktop {

struct InitialWindow {
  RECT bounds;
  bool maximized;
};

InitialWindow LoadWindow();
void SaveWindow(HWND window);
bool CloseToTray();
bool SetCloseToTray(bool enabled);
bool LaunchAtLogin();
bool SetLaunchAtLogin(bool enabled);

}  // namespace desktop

#endif  // RUNNER_DESKTOP_PREFERENCES_H_
