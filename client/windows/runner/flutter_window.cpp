#include "flutter_window.h"

#include <cstdint>
#include <optional>
#include <variant>

#include <dwmapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter/event_stream_handler_functions.h>

#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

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

  const flutter::MethodChannel<flutter::EncodableValue> window_frame_channel(
      flutter_controller_->engine()->messenger(), "gim/window_frame",
      &flutter::StandardMethodCodec::GetInstance());
  window_frame_channel.SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "setBorderColor") {
          result->NotImplemented();
          return;
        }

        uint32_t argb = 0;
        const auto* arguments = call.arguments();
        if (arguments == nullptr) {
          result->Error("invalid_arguments", "Expected an ARGB color integer.");
          return;
        }
        if (const auto* value32 = std::get_if<int32_t>(arguments)) {
          argb = static_cast<uint32_t>(*value32);
        } else if (const auto* value64 = std::get_if<int64_t>(arguments)) {
          argb = static_cast<uint32_t>(*value64);
        } else {
          result->Error("invalid_arguments", "Expected an ARGB color integer.");
          return;
        }

        const COLORREF border_color =
            RGB((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);
        const HRESULT status =
            DwmSetWindowAttribute(GetHandle(), DWMWA_BORDER_COLOR,
                                  &border_color, sizeof(border_color));
        if (SUCCEEDED(status)) {
          result->Success();
        } else {
          result->Error("dwm_failed",
                        "Windows could not apply the native border color.");
        }
      });

  flutter::EventChannel<flutter::EncodableValue> system_color_channel(
      flutter_controller_->engine()->messenger(), "gim/system_color",
      &flutter::StandardMethodCodec::GetInstance());
  system_color_channel.SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
          [this](const flutter::EncodableValue* arguments,
                 std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&&
                     events)
              -> std::unique_ptr<
                  flutter::StreamHandlerError<flutter::EncodableValue>> {
            system_color_event_sink_ = std::move(events);
            DWORD color = 0;
            BOOL opaque_blend = FALSE;
            if (system_color_event_sink_ &&
                SUCCEEDED(DwmGetColorizationColor(&color, &opaque_blend))) {
              system_color_event_sink_->Success(
                  flutter::EncodableValue(static_cast<int64_t>(color)));
            }
            return nullptr;
          },
          [this](const flutter::EncodableValue* arguments)
              -> std::unique_ptr<
                  flutter::StreamHandlerError<flutter::EncodableValue>> {
            system_color_event_sink_.reset();
            return nullptr;
          }));

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (message == WM_DWMCOLORIZATIONCOLORCHANGED &&
      system_color_event_sink_) {
    system_color_event_sink_->Success(
        flutter::EncodableValue(static_cast<int64_t>(
            static_cast<uint32_t>(wparam))));
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
