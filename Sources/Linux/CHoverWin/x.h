// The X connections of CHoverWin, and the trapping of the errors their requests raise. Internal to CHoverWin.
#pragma once
#include <X11/Xlib.h>

/// A connection of its own to $DISPLAY, null without one. Its errors never reach the process's handler: see hvx_errors.
Display *hvx_open(void);
/// The error code of the last error raised on this thread by a request on a connection from hvx_open, 0 for none; and forgets it.
/// Call XSync first to be sure the request has been answered.
int hvx_errors(void);
