#!/usr/bin/env python3
"""Verify the pinned Flutter shutdown patch using isolated extracted C++ seams.

Requires python3, git, g++, pkg-config and GTK3/GLib development packages.
Never writes --flutter-source. This is NOT a complete Flutter engine test run.
"""
import argparse
import hashlib
import shlex
import subprocess
import tempfile
from pathlib import Path

PREFIX = Path("engine/src/flutter/shell/platform/linux")
HASHES = {
    "fl_engine.cc": "1768f417b1a99b028842cbd5660bbedb659c41f45bfac86a087c68efd5f2dd1a",
    "fl_engine_test.cc": "3b53bfb81992b1ab9dc02ad01ab0d9446d2dd20f0ba6bfd98d6658b42341aab7",
    "fl_view.cc": "1e6b7a26c40eaf6af501bdab455ce0c07ebfc7c909aff535ef8d679b55022e66",
    "fl_view_test.cc": "8181ecc0dbe36d96b9b3f7233d5bfffcf9cde36c9369f61c865304e6d6932c0d",
}

def function(source, signature):
    start = source.index(signature)
    opening = source.index("{", start)
    level = 1
    end = opening + 1
    while level:
        level += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end] + "\n"

ENGINE_PRELUDE = r'''
#include <gio/gio.h>
#include <cassert>
#include <cstdio>
#include "flutter/shell/platform/embedder/embedder.h"
namespace flutter { constexpr FlutterViewId kFlutterImplicitViewId = 0; }
using FlRenderable = GObject;
struct FlEngine { GObject parent; GMutex renderables_mutex; GHashTable* renderables_by_view_id; FlutterEngine engine; FlutterEngineProcTable embedder_api; };
struct FlEngineClass { GObjectClass parent; };
#define FL_IS_ENGINE(x) (G_IS_OBJECT(x))
static void fl_engine_class_init(FlEngineClass*);
static void fl_engine_init(FlEngine*);
G_DEFINE_TYPE(FlEngine, fl_engine, G_TYPE_OBJECT)
static void weak_free(gpointer p) { g_weak_ref_clear(static_cast<GWeakRef*>(p)); g_free(p); }
static void finalize(GObject* o) { auto e = reinterpret_cast<FlEngine*>(o); g_hash_table_unref(e->renderables_by_view_id); g_mutex_clear(&e->renderables_mutex); G_OBJECT_CLASS(fl_engine_parent_class)->finalize(o); }
static void fl_engine_class_init(FlEngineClass* c) { G_OBJECT_CLASS(c)->finalize = finalize; }
static void fl_engine_init(FlEngine* e) { g_mutex_init(&e->renderables_mutex); e->renderables_by_view_id = g_hash_table_new_full(g_direct_hash, g_direct_equal, nullptr, weak_free); }
static GQuark fl_engine_error_quark() { return g_quark_from_static_string("probe-engine"); }
constexpr int FL_ENGINE_ERROR_FAILED = 1;
'''

ENGINE_TESTS = r'''
static int calls, mode, completed;
static gboolean success;
static GQuark error_domain;
static FlutterEngineResult mock_remove(FlutterEngine, const FlutterRemoveViewInfo* info) {
  calls++;
  if (info->view_id == 0 || mode == 2) return kInvalidArguments;
  FlutterRemoveViewResult result = {};
  result.struct_size = sizeof(result); result.removed = mode != 1; result.user_data = info->user_data;
  info->remove_view_callback(&result); return kSuccess;
}
static void done(GObject*, GAsyncResult* r, gpointer) {
  GError* error = nullptr;
  success = g_task_propagate_boolean(G_TASK(r), &error);
  error_domain = error ? error->domain : 0;
  g_clear_error(&error); completed++;
}
static void died(gpointer p, GObject*) { *static_cast<bool*>(p) = true; }
int main() {
  for (int scenario = 0; scenario < 5; scenario++) {
    const bool implicit = scenario == 0 || scenario == 4;
    const auto id = implicit ? 0 : 123;
    calls = completed = 0; mode = scenario == 2 ? 1 : scenario == 3 ? 2 : 0;
    auto engine = reinterpret_cast<FlEngine*>(g_object_new(fl_engine_get_type(), nullptr));
    engine->embedder_api.RemoveView = mock_remove;
    auto renderable = G_OBJECT(g_object_new(G_TYPE_OBJECT, nullptr));
    set_renderable(engine, id, renderable);
    auto cancel = g_cancellable_new();
    if (scenario == 4) g_cancellable_cancel(cancel);
    fl_engine_remove_view(engine, id, cancel, done, nullptr);
    assert(g_hash_table_size(engine->renderables_by_view_id) == 0);
    assert(completed == 0);
    while (completed == 0) g_main_context_iteration(nullptr, TRUE);
    assert(completed == 1);
    if (scenario == 0 && (calls != 0 || !success)) {
      fprintf(stderr, "REGRESSION FAIL: expected calls=0 success=1; got calls=%d success=%d\n", calls, success);
      return 4;
    }
    assert(calls == (implicit ? 0 : 1));
    assert(success == (scenario == 0 || scenario == 1));
    if (scenario == 4) assert(error_domain == G_IO_ERROR);
    bool engine_gone = false, view_gone = false;
    g_object_weak_ref(G_OBJECT(engine), died, &engine_gone);
    g_object_weak_ref(renderable, died, &view_gone);
    g_object_unref(renderable); g_object_unref(cancel); g_object_unref(engine);
    while (g_main_context_iteration(nullptr, FALSE)) {}
    assert(engine_gone && view_gone);
    printf("%s scenario=%d id=%d embedder_calls=%d callback=%d success=%d renderable_removed=1 finalized=1\n", "engine", scenario, id, calls, completed, success);
  }
}
'''

VIEW_PRELUDE = r'''
#include <cstdio>
#include <cstdlib>
struct GtkWidget { int generation = 1; bool live = true; };
struct GtkIMContext { GtkWidget* client = nullptr; int generation = 0; int calls = 0; };
struct FlTextInputHandler { GtkWidget* widget = nullptr; GtkIMContext context; };
struct FlEngine { FlTextInputHandler* handler; };
struct FlView : GtkWidget { FlEngine* engine; GtkWidget* renderer; };
#define FL_VIEW(w) static_cast<FlView*>(w)
#define GTK_WIDGET(w) static_cast<GtkWidget*>(w)
struct ParentClass { void (*realize)(GtkWidget*); void (*unrealize)(GtkWidget*); };
#define GTK_WIDGET_CLASS(c) (c)
static ParentClass* fl_view_parent_class;
static int parent_calls, child_calls, failures;
static void check(bool result, const char* message) { if (!result) { fprintf(stderr, "FAIL %s\n", message); failures++; } }
static FlTextInputHandler* fl_engine_get_text_input_handler(FlEngine* e) { return e->handler; }
static GtkWidget* fl_text_input_handler_get_widget(FlTextInputHandler* h) { return h->widget; }
static GtkIMContext* fl_text_input_handler_get_im_context(FlTextInputHandler* h) { return &h->context; }
static void gtk_im_context_set_client_window(GtkIMContext* c, GtkWidget* w) {
  if (c->client) check(c->client->live, "detach happened after native owner invalidation");
  if (w) check(w->live && child_calls > 0, "reattach before parent/renderer realization");
  c->client = w; c->generation = w ? w->generation : 0; c->calls++;
}
static void fl_text_input_handler_set_widget(FlTextInputHandler* h, GtkWidget* w) {
  h->widget = w; gtk_im_context_set_client_window(&h->context, w);
}
static void gtk_widget_realize(GtkWidget* w) { w->live = true; child_calls++; }
static void parent_realize(GtkWidget* w) { w->live = true; w->generation++; parent_calls++; }
static void parent_unrealize(GtkWidget* w) {
  auto v = FL_VIEW(w);
  if (v->engine && v->engine->handler && v->engine->handler->widget == w)
    check(v->engine->handler->context.client == nullptr, "input must detach before parent unrealize");
  w->live = false; parent_calls++;
}
'''

VIEW_TESTS = r'''
int main() {
  ParentClass parent = {parent_realize, parent_unrealize}; fl_view_parent_class = &parent;
  for (int owner = 0; owner < 3; owner++) {
    FlTextInputHandler handler; FlEngine engine{&handler}; GtkWidget renderer, other;
    FlView view; view.engine=&engine; view.renderer=&renderer;
    child_calls=1; parent_calls=0;
    GtkWidget* active = owner == 0 ? &view : owner == 1 ? &other : nullptr;
    fl_text_input_handler_set_widget(&handler, active);
    int initial_calls=handler.context.calls;
    fl_view_unrealize(&view);
    check(parent_calls == 1, "parent unrealize exactly once");
    check(handler.widget == active, "logical focus preserved");
    check(handler.context.client == (owner == 0 ? nullptr : active), "only owner detaches");
    check(handler.context.calls == initial_calls + (owner == 0), "no non-owner input mutation");
    fl_view_unrealize(&view);
    check(handler.widget == active, "repeat unrealize preserves logical focus");
    child_calls=0;
    fl_view_realize(&view);
    check(child_calls == 1, "renderer realizes before reattach");
    check(handler.context.client == active, "owner reattaches / non-owner unchanged");
    if (owner == 0) check(handler.context.generation == view.generation, "new native window generation attached");
    fl_view_unrealize(&view);
    fl_text_input_handler_set_widget(&handler, &other);
    fl_view_realize(&view);
    check(handler.widget == &other && handler.context.client == &other, "re-realize cannot steal changed owner");
    dispose_input(&view);
    check(handler.widget == &other, "dispose cannot clear other owner");
    fl_text_input_handler_set_widget(&handler, &view);
    fl_view_unrealize(&view);
    dispose_input(&view); dispose_input(&view);
    check(handler.widget == nullptr && handler.context.client == nullptr, "dispose clears owner idempotently");
  }
  GtkWidget renderer; FlView view; view.renderer=&renderer; view.engine=nullptr;
  fl_view_unrealize(&view); fl_view_realize(&view); dispose_input(&view);
  FlEngine engine{nullptr}; view.engine=&engine;
  fl_view_unrealize(&view); fl_view_realize(&view); dispose_input(&view);
  printf("view lifecycle regression failures=%d\n", failures);
  return failures ? 4 : 0;
}
'''

def run(command, **kwargs):
    print("COMMAND", shlex.join(map(str, command)), flush=True)
    return subprocess.run(command, timeout=120, **kwargs)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flutter-source", type=Path, required=True,
                        help="Flutter repository root (contains engine/src/flutter)")
    args = parser.parse_args()
    root = args.flutter_source.resolve()
    patch = Path(__file__).resolve().parent / "patches/flutter-linux-shutdown.patch"
    originals = {}
    for name, expected in HASHES.items():
        content = (root / PREFIX / name).read_bytes()
        actual = hashlib.sha256(content).hexdigest()
        if actual != expected:
            raise SystemExit(f"Pinned source mismatch {name}: {actual}")
        originals[name] = content.decode()
        print(f"SOURCE {name} sha256={actual}")
    print("PATCH sha256=" + hashlib.sha256(patch.read_bytes()).hexdigest())
    flags = shlex.split(subprocess.check_output(["pkg-config", "--cflags", "--libs", "gio-2.0"], text=True))
    with tempfile.TemporaryDirectory(prefix="flutter-shutdown-") as directory:
        work = Path(directory)
        for name, content in originals.items():
            target = work / PREFIX / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content)
        run(["git", "apply", "--check", patch], cwd=work, check=True)
        run(["git", "apply", patch], cwd=work, check=True)
        print("PATCH_APPLY_EXIT=0", flush=True)
        for label, sources in [("baseline", originals), ("candidate", {n: (work / PREFIX / n).read_text() for n in originals})]:
            engine = sources["fl_engine.cc"]
            engine_cpp = ENGINE_PRELUDE + "\n".join(function(engine, signature) for signature in [
                "static void set_renderable(", "static void remove_renderable(",
                "static void view_removed_cb(", "void fl_engine_remove_view("])
            engine_cpp += ENGINE_TESTS
            view = sources["fl_view.cc"]
            realize = function(view, "static void fl_view_realize(")
            unrealize = (function(view, "static void fl_view_unrealize(")
                         if "static void fl_view_unrealize(" in view
                         else "static void fl_view_unrealize(GtkWidget* w) { GTK_WIDGET_CLASS(fl_view_parent_class)->unrealize(w); }")
            if label == "candidate" and "widget_class->unrealize = fl_view_unrealize;" not in view:
                raise SystemExit("Candidate unrealize vfunc is not registered")
            dispose = function(view, "static void fl_view_dispose(")
            start = dispose.index("  if (self->engine != nullptr)")
            stop = dispose.index("    // Release the view ID", start)
            dispose_input = "static void dispose_input(FlView* self) {\n" + dispose[start:stop] + "  }\n}\n"
            view_cpp = VIEW_PRELUDE + realize + unrealize + dispose_input + VIEW_TESTS
            if label == "candidate":
                if "focus_out(" in unrealize or "reset(" in unrealize:
                    raise SystemExit("Unrealize must not reset or focus out input")
                api_source = work / "view-api-check.cc"
                api_source.write_text("""
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_view.h"
struct _FlView { GtkBox parent_instance; FlEngine* engine; GtkWidget* renderer; };
static GtkWidgetClass* fl_view_parent_class;
""" + realize + unrealize)
                gtk_flags = shlex.split(subprocess.check_output(
                    ["pkg-config", "--cflags", "gtk+-3.0"], text=True))
                run(["g++", "-std=c++17", "-DFLUTTER_LINUX_COMPILATION",
                     "-fsyntax-only", str(api_source),
                     "-I" + str(root / "engine/src"), *gtk_flags], check=True)
                print("REAL_GTK_FLUTTER_HEADER_SYNTAX_EXIT=0", flush=True)
            for seam, cpp, compiler_flags in [("engine", engine_cpp, flags), ("view", view_cpp, [])]:
                path = work / f"{label}-{seam}.cc"
                path.write_text(cpp)
                binary = path.with_suffix("")
                run(["g++", "-std=c++17", str(path), "-I" + str(root / "engine/src"), *compiler_flags, "-o", str(binary)], check=True)
                result = run([str(binary)])
                expected = 4 if label == "baseline" else 0
                print(f"REGRESSION {label}-{seam} EXIT={result.returncode} EXPECTED={expected}", flush=True)
                if result.returncode != expected:
                    raise SystemExit(f"Unexpected regression result: {label}-{seam}")
    for name, expected in HASHES.items():
        if hashlib.sha256((root / PREFIX / name).read_bytes()).hexdigest() != expected:
            raise SystemExit(f"Source changed unexpectedly: {name}")
    print("PASS: exact patch apply, original red / candidate green, sources unchanged")
    print("LIMIT: extracted function mocks, not a complete Flutter/GTK runtime build")

if __name__ == "__main__":
    main()
