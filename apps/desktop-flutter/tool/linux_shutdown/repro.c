#include <gtk/gtk.h>
#include <stdio.h>
#include <string.h>

int run_ime(GtkWidget *window, GtkWidget *area, GtkIMContext *im,
            GdkWindow *client, gboolean cycle);
GdkWindow *cycle_client(GtkWidget *area, GtkIMContext *im, GdkWindow *old);

static void drain(void) {
  while (g_main_context_iteration(NULL, FALSE)) {}
}

static gboolean check_owner(GdkWindow *client, GtkWidget *widget) {
  gpointer owner = NULL;
  gdk_window_get_user_data(client, &owner);
  g_print("WINDOW owner=%s destroyed=%d\n", owner ? "present" : "null",
          gdk_window_is_destroyed(client));
  return owner == widget && gdk_window_is_destroyed(client) == (widget == NULL);
}

GdkWindow *cycle_client(GtkWidget *area, GtkIMContext *im, GdkWindow *old) {
  gtk_im_context_set_client_window(im, NULL);
  gtk_widget_unrealize(area);
  if (!check_owner(old, NULL)) return NULL;
  gtk_widget_realize(area);
  if (!gtk_widget_get_mapped(area)) gtk_widget_map(area);
  GdkWindow *next = gtk_widget_get_window(area);
  if (!next || next == old || !check_owner(next, area)) return NULL;
  gtk_im_context_set_client_window(im, next);
  g_print("REATTACHED new-client-window\n");
  return g_object_ref(next);
}

static gboolean loaded_module(const char *expected) {
  FILE *maps = fopen("/proc/self/maps", "r");
  if (!maps) return FALSE;
  gchar *line = NULL;
  size_t capacity = 0;
  gboolean found = FALSE;
  while (getline(&line, &capacity, maps) >= 0) {
    gchar *path = strchr(line, '/');
    if (path && !strcmp(g_strchomp(path), expected)) {
      g_print("MODULE=%s\n", path);
      found = TRUE;
      break;
    }
  }
  g_free(line);
  fclose(maps);
  return found;
}

int main(int argc, char **argv) {
  if (argc != 3) return 2;
  const char *mode = argv[1], *module = argv[2];
  gboolean late = !strcmp(mode, "late"), early = !strcmp(mode, "early");
  gboolean retained = !strcmp(mode, "retained"), cycle = !strcmp(mode, "cycle");
  gboolean ime = !strcmp(mode, "ime") || !strcmp(mode, "ime-cycle");
  if (!late && !early && !retained && !cycle && !ime) return 2;
  if (!gtk_init_check(NULL, NULL)) {
    g_printerr("GTK could not open the private display\n");
    return 2;
  }
  GtkWidget *window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget *area = gtk_drawing_area_new();
  gtk_container_add(GTK_CONTAINER(window), area);
  gtk_widget_show_all(window);
  drain();
  GdkWindow *client = g_object_ref(gtk_widget_get_window(area));
  GtkIMContext *im = gtk_im_multicontext_new();
  gtk_im_multicontext_set_context_id(GTK_IM_MULTICONTEXT(im), "fcitx");
  gtk_im_context_set_client_window(im, client);
  gtk_im_context_set_use_preedit(im, TRUE);
  gtk_im_context_focus_in(im);
  if (!loaded_module(module) || !check_owner(client, area)) {
    g_printerr("Expected actual host Fcitx and live GTK client window: %s\n", module);
    return 2;
  }
  g_print("MODE=%s GTK=%u.%u.%u GLib=%u.%u.%u\n", mode,
          gtk_get_major_version(), gtk_get_minor_version(), gtk_get_micro_version(),
          glib_major_version, glib_minor_version, glib_micro_version);
  if (ime) return run_ime(window, area, im, client, !strcmp(mode, "ime-cycle"));
  if (cycle) {
    GdkWindow *next = cycle_client(area, im, client);
    if (!next) return 2;
    g_object_unref(client);
    client = next;
  }
  if (retained) g_object_ref(area);
  if (!late) gtk_im_context_set_client_window(im, NULL);
  gtk_widget_destroy(window);
  drain();
  if (!check_owner(client, NULL)) return 2;
  if (late) gtk_im_context_set_client_window(im, NULL);
  gtk_im_context_set_client_window(im, NULL);
  g_object_unref(im);
  g_object_unref(client);
  if (retained) g_object_unref(area);
  drain();
  g_print("CLEAN_RETURN\n");
  return 0;
}
