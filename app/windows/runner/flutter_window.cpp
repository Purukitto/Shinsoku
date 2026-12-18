#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "notices.h"
#include "utils.h"

namespace {

// Marks this app's window, so a second launch can tell it apart from other
// Flutter apps' windows, which share the runner's window class.
constexpr const wchar_t kInstanceProp[] = L"xyz.purukitto.shinsoku";

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

FlutterWindow::~FlutterWindow() {}

HWND FlutterWindow::FindRunning() {
  HWND found = nullptr;
  ::EnumWindows(
      [](HWND window, LPARAM lparam) -> BOOL {
        if (!::GetPropW(window, kInstanceProp)) {
          return TRUE;
        }
        *reinterpret_cast<HWND*>(lparam) = window;
        return FALSE;
      },
      reinterpret_cast<LPARAM>(&found));
  return found;
}

UINT FlutterWindow::ShowMessage() {
  static const UINT message =
      ::RegisterWindowMessageW(L"xyz.purukitto.shinsoku.show");
  return message;
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  ::SetPropW(GetHandle(), kInstanceProp, reinterpret_cast<HANDLE>(1));
  instance_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "shinsoku/instance",
          &flutter::StandardMethodCodec::GetInstance());
  // Alt+Shift+D from any app: on or off as Settings says. Answers false when
  // another app already holds the key.
  instance_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* on = std::get_if<bool>(call.arguments());
        if (call.method_name() != "quickAddKey" || !on) {
          result->NotImplemented();
          return;
        }
        ::UnregisterHotKey(GetHandle(), kQuickAddHotkey);
        const bool held =
            !*on || ::RegisterHotKey(GetHandle(), kQuickAddHotkey,
                                     MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, 'D');
        result->Success(flutter::EncodableValue(held));
      });
  notices_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "shinsoku/notices",
          &flutter::StandardMethodCodec::GetInstance());
  notices_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
        if (call.method_name() != "show" || !args) {
          result->NotImplemented();
          return;
        }
        const auto text = [args](const char* key) {
          const auto found = args->find(flutter::EncodableValue(key));
          const auto* value = found == args->end()
                                  ? nullptr
                                  : std::get_if<std::string>(&found->second);
          return value ? Utf16FromUtf8(*value) : std::wstring();
        };
        const bool shown = notices::Init(GetHandle(), kNoticeClickMessage) &&
                           notices::Show(text("xml"), text("tag"));
        result->Success(flutter::EncodableValue(shown));
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // started at sign-in: the app stays in the tray until opened
    if (!start_hidden_) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  ::UnregisterHotKey(GetHandle(), kQuickAddHotkey);
  ::RemovePropW(GetHandle(), kInstanceProp);
  notices::Shutdown();
  notices_channel_ = nullptr;
  instance_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == ShowMessage() && instance_channel_) {
    instance_channel_->InvokeMethod("show", nullptr);
    return 0;
  }
  if (message == WM_HOTKEY && wparam == kQuickAddHotkey && instance_channel_) {
    instance_channel_->InvokeMethod("quickAdd", nullptr);
    return 0;
  }
  if (message == kNoticeClickMessage) {
    std::unique_ptr<std::wstring> arguments(
        reinterpret_cast<std::wstring*>(lparam));
    if (notices_channel_) {
      notices_channel_->InvokeMethod(
          "clicked", std::make_unique<flutter::EncodableValue>(
                         Utf8FromUtf16(arguments->c_str())));
    }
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

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
