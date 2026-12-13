#include "renderer_policy.h"

#include <epoxy/gl.h>
#include <gtk/gtk.h>

#include <cstring>

namespace {

bool IsTrue(const char* value) {
  return value && (g_str_equal(value, "1") ||
                   g_ascii_strcasecmp(value, "true") == 0 ||
                   g_ascii_strcasecmp(value, "yes") == 0 ||
                   g_ascii_strcasecmp(value, "on") == 0);
}

bool IsFalse(const char* value) {
  return value && (g_str_equal(value, "0") ||
                   g_ascii_strcasecmp(value, "false") == 0 ||
                   g_ascii_strcasecmp(value, "no") == 0 ||
                   g_ascii_strcasecmp(value, "off") == 0);
}

}  // namespace

bool webhtv_should_enable_impeller(const char* override_value,
                                   const char* always_software,
                                   const char* renderer) {
  if (IsTrue(override_value)) return true;
  if (IsFalse(override_value) || IsTrue(always_software)) return false;
  if (!renderer) return true;

  // Impeller GLES makes large backdrop filters costly on CPU rasterizers.
  g_autofree gchar* name = g_ascii_strdown(renderer, -1);
  return !g_str_has_prefix(name, "llvmpipe") &&
         !g_str_has_prefix(name, "softpipe") &&
         !g_str_has_prefix(name, "software rasterizer") &&
         !std::strstr(name, "swrast") && !std::strstr(name, "swiftshader");
}

bool webhtv_resolve_enable_impeller() {
  const char* override_value = g_getenv("WEBHTV_IMPELLER");
  const char* always_software = g_getenv("LIBGL_ALWAYS_SOFTWARE");
  if (IsTrue(override_value) || IsFalse(override_value) ||
      IsTrue(always_software)) {
    return webhtv_should_enable_impeller(override_value, always_software, nullptr);
  }

  // Ask GTK for a context on its actual display before creating the FlView.
  GdkWindow* root = gdk_get_default_root_window();
  if (!root) return true;
  g_autoptr(GdkGLContext) probe = gdk_window_create_gl_context(root, nullptr);
  if (!probe || !gdk_gl_context_realize(probe, nullptr)) return true;

  GdkGLContext* previous = gdk_gl_context_get_current();
  if (previous) g_object_ref(previous);
  gdk_gl_context_make_current(probe);
  const char* renderer = nullptr;
  if (gdk_gl_context_get_current() == probe) {
    renderer = reinterpret_cast<const char*>(glGetString(GL_RENDERER));
  }
  const bool enable = webhtv_should_enable_impeller(nullptr, nullptr, renderer);
  if (previous) {
    gdk_gl_context_make_current(previous);
    g_object_unref(previous);
  } else {
    gdk_gl_context_clear_current();
  }
  return enable;
}
