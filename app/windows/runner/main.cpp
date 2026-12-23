#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  // Launched by the startup entry (see autostart_service.dart).
  const bool autostart =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--autostart") != command_line_arguments.end();
  // A new build putting itself in place of the installed one (see
  // version_service.dart): it runs while that copy is still quitting, shows
  // no window, and must not take the place of the copy it starts after.
  const bool applying =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--apply-update") != command_line_arguments.end();

  // The screenshot harness (lib/main_screenshots.dart): it runs beside the
  // installed app, on mock data and in folders of its own.
  const bool screenshots =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--screenshots") != command_line_arguments.end();

  // One copy per user session: two would run two engines over the same
  // download files. Opening the app again brings the running copy forward;
  // a startup launch while it already runs just exits.
  HANDLE single_instance =
      applying || screenshots
          ? nullptr
          : ::CreateMutexW(nullptr, FALSE, L"Local\\xyz.purukitto.shinsoku");
  if (single_instance && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND running = FlutterWindow::FindRunning();
    if (running && !autostart) {
      DWORD pid = 0;
      ::GetWindowThreadProcessId(running, &pid);
      ::AllowSetForegroundWindow(pid);
      ::PostMessageW(running, FlutterWindow::ShowMessage(), 0, 0);
    }
    ::CloseHandle(single_instance);
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, autostart || applying);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"shinsoku", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance) ::CloseHandle(single_instance);
  return EXIT_SUCCESS;
}
