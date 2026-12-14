#include <TargetConditionals.h>
#include <dispatch/dispatch.h>
#include <stdlib.h>
#include <string.h>

#if !TARGET_OS_SIMULATOR || !TARGET_OS_IOS
#error This loader is only for the iOS Simulator.
#endif

extern void ios_reloaded_start(void *);
__attribute__((constructor))
static void start(void) {
    const char *disabled = getenv("IOS_RELOADED_DISABLE");
    const char *previews = getenv("XCODE_RUNNING_FOR_PREVIEWS");
    if (getenv("IOS_RELOADED_SESSION") && getenv("IOS_RELOADED_TOKEN") &&
        (!previews || strcmp(previews, "1")) && (!disabled || strcmp(disabled, "1"))) {
        // Run after launch rather than executing Swift inside the image initializer.
        dispatch_async_f(dispatch_get_main_queue(), NULL, ios_reloaded_start);
    }
}
