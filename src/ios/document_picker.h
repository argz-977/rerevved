#pragma once

#include <stddef.h>

// iOS replacements for the desktop file and folder dialogs used by the
// first-run content selector, plus the screen and progress helpers an
// extraction needs. C linkage so the SDK selector can call them on iOS.
//
// All functions run on the main thread and block while the picker is shown,
// pumping the run loop like the SDL dialogs do on desktop.
#ifdef __cplusplus
extern "C"
{
#endif

    enum RerevvedIosPickKind
    {
        // One file, read in place: an ISO, a title update package or a default.xexp.
        kRerevvedIosPickFile = 0,
        // A folder, copied into Documents/game because access to a folder
        // outside the sandbox may not last until the next launch.
        kRerevvedIosPickFolder = 1,
    };

    // Shows the picker, opened at Documents so files added with the Files app or
    // Finder are listed first. Writes a UTF-8 path the app can read to `out`.
    // A picked file keeps its security-scoped access until the app exits.
    // Returns 0 on cancel or failure.
    int rerevved_ios_pick_path(int kind, char* out, size_t capacity);

    // Keeps the screen on, so a locked device does not suspend an extraction.
    void rerevved_ios_keep_awake(int awake);

    // A progress panel over the app. `fraction` is 0..1, or negative for an
    // indefinite bar. Updates pump the run loop so the panel redraws.
    void rerevved_ios_progress_begin(const char* title);
    void rerevved_ios_progress_update(double fraction, const char* detail);
    void rerevved_ios_progress_end(void);

#ifdef __cplusplus
}
#endif
