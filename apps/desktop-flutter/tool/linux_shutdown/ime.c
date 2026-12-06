#include <gtk/gtk.h>
#include <string.h>

GdkWindow *cycle_client(GtkWidget *area, GtkIMContext *im, GdkWindow *old);
int run_ime(GtkWidget *window, GtkWidget *area, GtkIMContext *im,
            GdkWindow *client, gboolean cycle);

typedef struct {
  GtkWidget *window, *area;
  GtkIMContext *im;
  GdkWindow *client;
  GString *committed;
  guint step, round, preedits;
  gboolean cycle;
  int result;
} ImeProbe;

static gchar *current_preedit(GtkIMContext *im) {
  gchar *text;
  gtk_im_context_get_preedit_string(im, &text, NULL, NULL);
  return text;
}

static void on_preedit(GtkIMContext *im, gpointer data) {
  ImeProbe *probe = data;
  g_autofree gchar *text = current_preedit(im);
  if (*text) probe->preedits++;
  g_print("PREEDIT=%s\n", text);
}

static void on_commit(GtkIMContext *im, const gchar *text, gpointer data) {
  (void)im;
  ImeProbe *probe = data;
  g_string_append(probe->committed, text);
  g_print("COMMIT=%s\n", text);
}

static gboolean send_key(ImeProbe *probe, guint keyval) {
  GdkKeymap *keymap = gdk_keymap_get_for_display(gdk_display_get_default());
  g_autofree GdkKeymapKey *keys = NULL;
  gint count = 0;
  if (!gdk_keymap_get_entries_for_keyval(keymap, keyval, &keys, &count) || !count)
    return FALSE;
  GdkEvent *event = gdk_event_new(GDK_KEY_PRESS);
  event->key.window = g_object_ref(probe->client);
  event->key.send_event = TRUE;
  event->key.keyval = keyval;
  event->key.hardware_keycode = keys[0].keycode;
  event->key.group = keys[0].group;
  gboolean handled = gtk_im_context_filter_keypress(probe->im, &event->key);
  event->type = GDK_KEY_RELEASE;
  gtk_im_context_filter_keypress(probe->im, &event->key);
  gdk_event_free(event);
  g_print("KEY=%u handled=%d\n", keyval, handled);
  return handled;
}

static gboolean finish(ImeProbe *probe, int result) {
  gtk_im_context_set_client_window(probe->im, NULL);
  gtk_widget_destroy(probe->window);
  gtk_im_context_set_client_window(probe->im, NULL);
  g_object_unref(probe->im);
  g_object_unref(probe->client);
  probe->result = result;
  gtk_main_quit();
  return G_SOURCE_REMOVE;
}

static gboolean tick(gpointer data) {
  static const char keys[] = "nihao ni";
  ImeProbe *probe = data;
  guint step = probe->step++;
  if (step == 0 && probe->round == 0) {
    const char *commands[] = {"fcitx5-remote -s pinyin", "fcitx5-remote -o"};
    for (guint i = 0; i < G_N_ELEMENTS(commands); i++) {
      g_autoptr(GError) error = NULL;
      gint status;
      if (!g_spawn_command_line_sync(commands[i], NULL, NULL, &status, &error) ||
          !g_spawn_check_wait_status(status, &error)) {
        g_printerr("Private pinyin activation failed: %s\n", error->message);
        return finish(probe, 2);
      }
    }
    return G_SOURCE_CONTINUE;
  }
  if (step == 0) return G_SOURCE_CONTINUE;
  if (step <= sizeof(keys) - 1) {
    if (send_key(probe, keys[step - 1])) return G_SOURCE_CONTINUE;
    g_printerr("Fcitx did not handle round %u key %u\n", probe->round + 1, step);
    return finish(probe, 2);
  }
  if (step == sizeof(keys)) {
    g_autofree gchar *text = current_preedit(probe->im);
    if (strcmp(probe->committed->str, "你好") || !*text || !probe->preedits) {
      g_printerr("Expected Chinese commit and pending preedit\n");
      return finish(probe, 2);
    }
    gtk_im_context_reset(probe->im);
    return G_SOURCE_CONTINUE;
  }
  if (step == sizeof(keys) + 1) {
    g_autofree gchar *text = current_preedit(probe->im);
    if (strcmp(probe->committed->str, "你好ni") || *text) {
      g_printerr("Changed reset semantics: commit=%s, preedit=%s\n",
                 probe->committed->str, text);
      return finish(probe, 2);
    }
    g_print("ROUND=%u committed=%s nonempty_preedit=yes reset_preedit=empty\n",
            probe->round + 1, probe->committed->str);
    if (++probe->round == 1) {
      if (probe->cycle) {
        GdkWindow *next = cycle_client(probe->area, probe->im, probe->client);
        if (!next) return finish(probe, 2);
        g_object_unref(probe->client);
        probe->client = next;
      }
      probe->preedits = 0;
      probe->step = 0;
      g_string_truncate(probe->committed, 0);
    }
    return G_SOURCE_CONTINUE;
  }
  if (step <= sizeof(keys) + 3) {
    if (send_key(probe, step == sizeof(keys) + 2 ? 'n' : 'i'))
      return G_SOURCE_CONTINUE;
    return finish(probe, 2);
  }
  g_autofree gchar *text = current_preedit(probe->im);
  if (!*text || strcmp(probe->committed->str, "你好ni"))
    return finish(probe, 2);
  g_print("TEARDOWN active_preedit=%s\n", text);
  return finish(probe, 0);
}

int run_ime(GtkWidget *window, GtkWidget *area, GtkIMContext *im,
            GdkWindow *client, gboolean cycle) {
  ImeProbe probe = { .window = window, .area = area, .im = im, .client = client,
                     .committed = g_string_new(NULL), .cycle = cycle, .result = 2 };
  g_signal_connect(im, "commit", G_CALLBACK(on_commit), &probe);
  g_signal_connect(im, "preedit-changed", G_CALLBACK(on_preedit), &probe);
  g_timeout_add(300, tick, &probe);
  gtk_main();
  if (strcmp(probe.committed->str, "你好ni")) probe.result = 2;
  g_string_free(probe.committed, TRUE);
  if (!probe.result) g_print("CLEAN_RETURN\n");
  return probe.result;
}
