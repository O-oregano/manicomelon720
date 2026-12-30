// The Texel host reuses XeniOS' static iOS UI archive without launching its
// standalone UIApplication shell. Provide only the shell-level registration
// and command-line cvars that the archived delegate references; gameplay,
// settings, GPU Lab and library functionality remain linked from real sources.
#include <memory>

#include "xenia/base/cvar.h"
#include "xenia/ui/windowed_app.h"

DEFINE_path(cache_root, "",
            "Root path for cache files. If empty, the cache folder under the storage root will be used.",
            "Storage");
DEFINE_transient_path(target, "", "Specifies the target file to run.", "General");

#if !XE_UI_WINDOWED_APPS_IN_LIBRARY
namespace xe::ui {
WindowedApp::Creator GetWindowedAppCreator() { return nullptr; }
}  // namespace xe::ui
#endif
