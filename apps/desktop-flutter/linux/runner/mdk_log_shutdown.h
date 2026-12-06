#ifndef RUNNER_MDK_LOG_SHUTDOWN_H_
#define RUNNER_MDK_LOG_SHUTDOWN_H_

#include <gtk/gtk.h>
#include <cstdint>

extern "C" void MdkCallbacksUnregisterPort(int64_t handle);

inline void detach_mdk_log_before_view_destroy(GtkWidget* window, gpointer) {
  g_signal_handlers_disconnect_by_func(
      window, reinterpret_cast<gpointer>(detach_mdk_log_before_view_destroy),
      nullptr);
  // The process-global log port outlives players, but must not outlive Dart.
  MdkCallbacksUnregisterPort(0);
}

#endif  // RUNNER_MDK_LOG_SHUTDOWN_H_
