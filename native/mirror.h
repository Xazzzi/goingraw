#pragma once
#include "gr.h"

#ifdef __cplusplus
extern "C" {
#endif

// A window on the Mac that shows one eye. It drops frames rather than make the frame loop wait.
typedef struct gr_mirror gr_mirror;

// The main thread creates it, runs it until stop, and destroys it.
gr_mirror* gr_mirror_create(void);
void gr_mirror_run(gr_mirror* mirror);
void gr_mirror_destroy(gr_mirror* mirror);

// The rest is for the frame loop's thread.
void gr_mirror_stop(gr_mirror* mirror);
void gr_mirror_show(gr_mirror* mirror, int on);
// 0 once the user has closed it
int gr_mirror_shown(const gr_mirror* mirror);
// Once per frame, between drawing the eye and its release. The time is the frame's, in nanoseconds.
void gr_mirror_frame(gr_mirror* mirror, gr_context* ctx, gr_target* eye, int64_t time);
// frees what belongs to the context, before that is destroyed
void gr_mirror_release(gr_mirror* mirror);

#ifdef __cplusplus
}
#endif
