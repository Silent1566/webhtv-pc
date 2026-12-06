#include "../../linux/runner/mdk_log_shutdown.h"

#include <sys/resource.h>

namespace {
int detach_count;
int child_destroy_count;
int cancelled_count;

void after_detach(GtkWidget* window, gpointer) {
  g_assert_cmpint(detach_count, ==, 1);
  g_assert_cmpuint(g_signal_handler_find(
                      window, G_SIGNAL_MATCH_FUNC, 0, 0, nullptr,
                      reinterpret_cast<gpointer>(detach_mdk_log_before_view_destroy),
                      nullptr), ==, 0);
}

void child_destroyed(GtkWidget*, gpointer) {
  g_assert_cmpint(detach_count, ==, 1);
  ++child_destroy_count;
}

gboolean cancel_close(GtkWidget*, GdkEvent*, gpointer) {
  g_assert_cmpint(detach_count, ==, 0);
  g_assert_cmpint(child_destroy_count, ==, 0);
  ++cancelled_count;
  return TRUE;
}

GtkWidget* make_window() {
  detach_count = child_destroy_count = cancelled_count = 0;
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  g_object_ref_sink(window);
  g_signal_connect(window, "destroy",
                   G_CALLBACK(detach_mdk_log_before_view_destroy), nullptr);
  g_signal_connect(window, "destroy", G_CALLBACK(after_detach), nullptr);
  GtkWidget* child = gtk_label_new("Shutdown test");
  g_signal_connect(child, "destroy", G_CALLBACK(child_destroyed), nullptr);
  gtk_container_add(GTK_CONTAINER(window), child);
  gtk_widget_show_all(window);
  g_assert_cmpint(detach_count, ==, 0);
  return window;
}

void assert_destroyed() {
  g_assert_cmpint(detach_count, ==, 1);
  g_assert_cmpint(child_destroy_count, ==, 1);
}

void cancelled_close_then_destroy() {
  GtkWidget* window = make_window();
  g_signal_connect(window, "delete-event", G_CALLBACK(cancel_close), nullptr);
  gtk_window_close(GTK_WINDOW(window));
  while (g_main_context_iteration(nullptr, FALSE)) {}
  g_assert_cmpint(cancelled_count, ==, 1);
  g_assert_cmpint(detach_count, ==, 0);
  g_assert_cmpint(child_destroy_count, ==, 0);
  g_assert_true(gtk_widget_get_visible(window));
  gtk_widget_destroy(window);
  assert_destroyed();
  g_object_unref(window);
}

void repeated_destroy() {
  GtkWidget* window = make_window();
  gtk_widget_destroy(window);
  assert_destroyed();
  gtk_widget_destroy(window);
  assert_destroyed();
  // Also exercise an explicit repeated destroy signal.
  g_signal_emit_by_name(window, "destroy");
  assert_destroyed();
  g_object_unref(window);
}
}  // namespace

extern "C" void MdkCallbacksUnregisterPort(int64_t handle) {
  g_assert_cmpint(handle, ==, 0);
  g_assert_cmpint(child_destroy_count, ==, 0);
  ++detach_count;
  g_assert_cmpint(detach_count, ==, 1);
}

int main(int argc, char** argv) {
  const rlimit no_core = {0, 0};
  if (setrlimit(RLIMIT_CORE, &no_core) != 0) return 2;
  gtk_test_init(&argc, &argv, nullptr);
  g_test_add_func("/mdk-log/cancelled-close-then-destroy",
                  cancelled_close_then_destroy);
  g_test_add_func("/mdk-log/repeated-destroy", repeated_destroy);
  return g_test_run();
}
