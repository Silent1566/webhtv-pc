#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "win32_window.h"
#include "fullscreen_frame.h"
#include "player_menu_popup.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void FinishWindowTransition();
  void RequestWindowTransitionFrame();
  FullscreenFrame fullscreen_frame_;
  unsigned int frame_transition_generation_ = 0;
  unsigned int pending_frame_generation_ = 0;
  int pending_frame_phase_ = 0;
  bool frame_callback_pending_ = false;
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<PlayerMenuPopup> player_menu_popup_;
  bool dismissing_menu_click_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
